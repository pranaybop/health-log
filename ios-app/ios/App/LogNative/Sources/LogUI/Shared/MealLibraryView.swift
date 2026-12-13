import SwiftUI
import LogCore

struct MealLibraryView: View {
    @Environment(LogStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    let scope: String
    let current: BookmarkedMeal?
    let remaining: Int
    let add: ([MealItem], String?) -> Bool

    private enum Page: String, Identifiable, CaseIterable {
        case saved = "Saved", recent = "Recent", yesterday = "Yesterday"
        var id: String { rawValue }
    }

    @State private var page = Page.saved
    @State private var query = ""
    @State private var meals: [BookmarkedMeal] = []
    @State private var history: MealHistory?
    @State private var editor: BookmarkedMeal?
    @State private var deleting: BookmarkedMeal?
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if typeSize.isAccessibilitySize { tabs.pickerStyle(.menu) }
                    else { tabs.pickerStyle(.segmented) }
                } footer: {
                    Text("Choose items to review. Your diary changes only when you save the meal.")
                }
                if let issue { Text(issue).foregroundStyle(LogColor.critInk) }
                switch page {
                case .saved: saved
                case .recent: recent
                case .yesterday: yesterday
                }
            }
            .navigationTitle("Meal library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
            }
            .searchable(text: $query, prompt: "Search foods and meals")
            .onChange(of: page) { _, _ in query = "" }
            .onAppear(perform: reload)
            .onChange(of: store.diaryScope) { _, value in
                if value != scope { editor = nil; dismiss() }
            }
            .sheet(item: $editor) { meal in
                MealLibraryEditor(meal: meal, recent: history?.recent ?? []) { updated in
                    guard store.diaryScope == scope else { throw LogError.unauthorized }
                    meals = try MealLibrary.shared.save(updated, scope: scope)
                    issue = nil
                    query = ""
                }
            }
            .confirmationDialog("Remove this saved meal from the library?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { meal in
                Button("Remove", role: .destructive) {
                    guard store.diaryScope == scope else { return }
                    do { meals = try MealLibrary.shared.remove(id: meal.id, scope: scope); issue = nil }
                    catch { issue = "Couldn’t remove the saved meal. Please retry." }
                }
            } message: { _ in Text("Past diary entries will stay the same.") }
        }
    }

    private var tabs: some View {
        Picker("Library", selection: $page) {
            ForEach(Page.allCases) { tab in Text(tab.rawValue).tag(tab) }
        }
    }

    private func reload() {
        guard store.diaryScope == scope else { dismiss(); return }
        let now = TodayDebug.now ?? Date()
        history = MealHistory(meals: store.dashboard?.meals ?? [], now: now)
        do { meals = try MealLibrary.shared.saved(scope: scope) }
        catch { issue = "Couldn’t read saved meals on this phone. Please retry." }
    }

    private func matches(_ title: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query)
    }

    private func matchesMeal(_ meal: BookmarkedMeal) -> Bool {
        matches(meal.name) || meal.ingredients.contains { matches($0.item) }
    }

    @ViewBuilder private var saved: some View {
        Section {
            if let current {
                Button {
                    editor = current
                } label: {
                    Label("Save current items", systemImage: "bookmark")
                }
                .accessibilityIdentifier("meal.library.keep")
            }
            Button {
                editor = BookmarkedMeal(name: "", ingredients: [MealItem(item: "")], batchServings: 2)
            } label: {
                Label("New recipe", systemImage: "plus")
            }
            .accessibilityIdentifier("meal.library.newRecipe")
        } footer: {
            Text("Saved on this iPhone for your account. Editing a recipe leaves past entries unchanged.")
        }

        let results = meals.filter(matchesMeal)
        if results.isEmpty {
            Text(query.isEmpty ? "Add foods to your meal, then save the combination here. Or start a recipe from scratch." : "No matching meals.")
                .foregroundStyle(.secondary)
        } else {
            Section("Saved meals and recipes") {
                ForEach(results) { meal in
                    HStack(alignment: .center) {
                        reuse(meal)
                        Menu {
                            Button("Edit", systemImage: "pencil") { editor = meal }
                            Button("Remove", systemImage: "trash", role: .destructive) { deleting = meal }
                        } label: {
                            Image(systemName: "ellipsis.circle").frame(minWidth: 44, minHeight: 44)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Options for \(meal.name)")
                    }
                }
            }
        }
    }

    @ViewBuilder private var recent: some View {
        let foods = (history?.recent ?? []).filter { matches($0.item) }
        Section {
            if foods.isEmpty {
                Text(query.isEmpty ? "Foods from your diary will appear here after sync." : "No matching foods.")
                    .foregroundStyle(.secondary)
            }
            ForEach(foods) { food in
                foodButton(food)
            }
        } header: { Text("Recent foods") }
        footer: { Text("Each food uses your last logged amount. You can edit it before saving.") }
    }

    @ViewBuilder private var yesterday: some View {
        let groups = (history?.yesterday ?? []).filter(matchesMeal)
        Section {
            if groups.isEmpty {
                Text(query.isEmpty ? "No meals were logged for yesterday in the current diary." : "No matching meals.")
                    .foregroundStyle(.secondary)
            }
            ForEach(groups) { meal in
                reuse(meal)
                DisclosureGroup("Choose individual foods") {
                    ForEach(meal.ingredients) { food in foodButton(food) }
                }
            }
        } header: {
            Text("Repeat yesterday’s meals")
        } footer: {
            if let key = history?.yesterdayKey {
                Text("\(LogTime.weekdayDate(LogTime.noon(key))) · Based on your food day setting. The new entry uses the time in your current draft.")
            }
        }
    }

    private func foodButton(_ food: MealItem) -> some View {
        Button { use([food], type: nil) } label: { MealFoodSummary(food: food) }
            .disabled(remaining == 0)
    }

    private func reuse(_ meal: BookmarkedMeal) -> some View {
        let recipe = meal.batchServings != nil
        let needed = recipe ? 1 : meal.ingredients.count
        return Button {
            use(meal.itemsForDraft(), type: meal.mealType)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(meal.name).font(.headline)
                Text(meal.ingredients.map(\.item).joined(separator: ", ")).lineLimit(2)
                    .font(.subheadline).foregroundStyle(.secondary)
                if needed > remaining {
                    Text("Up to \(remaining) more items fit in this meal.").font(.caption)
                } else {
                    Text("\(recipe ? "One serving · " : "")\(Fmt.num(meal.perServing(.calories))) cal · \(Fmt.num(meal.perServing(.protein), 1)) g protein")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(needed > remaining)
        .accessibilityHint(recipe ? "Add one serving to your draft, then adjust the amount." : "Add these foods to your draft.")
    }

    private func use(_ rows: [MealItem], type: String?) {
        guard store.diaryScope == scope else { dismiss(); return }
        if add(rows, type) { dismiss() }
        else { issue = "Check the portions and keep the meal to 30 items or fewer." }
    }
}

private struct MealFoodSummary: View {
    let food: MealItem
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(food.item).font(.headline)
            Text([food.quantity, "\(Fmt.num(food.calories)) cal", "\(Fmt.num(food.proteinG, 1)) g protein"]
                .compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct MealLibraryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var meal: BookmarkedMeal
    let recent: [MealItem]
    let save: (BookmarkedMeal) throws -> Void
    @State private var problem: String?

    init(meal: BookmarkedMeal, recent: [MealItem], save: @escaping (BookmarkedMeal) throws -> Void) {
        _meal = State(initialValue: meal)
        self.recent = recent
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $meal.name)
                    Toggle("Recipe", isOn: Binding(get: { meal.batchServings != nil },
                                                  set: { meal.batchServings = $0 ? 2 : nil }))
                    if let count = meal.batchServings {
                        Stepper("Makes \(count) \(count == 1 ? "serving" : "servings")", value: Binding(
                            get: { meal.batchServings ?? 1 }, set: { meal.batchServings = $0 }), in: 1...100)
                    }
                    Picker("Meal", selection: $meal.mealType) {
                        Text("Not set").tag(String?.none)
                        ForEach(BookmarkedMeal.types, id: \.self) { type in Text(type.capitalized).tag(String?.some(type)) }
                    }
                } footer: {
                    if meal.name.utf16.count > 100 {
                        Text("Shorten the name to 100 characters.").foregroundStyle(LogColor.critInk)
                    } else {
                        Text(meal.batchServings == nil
                             ? "A saved meal adds the individual foods to your draft."
                             : "Enter amounts and nutrition for the whole batch. Choose how many servings to eat in the draft.")
                    }
                }
                if !meal.ingredients.isEmpty {
                    Section(meal.batchServings == nil ? "Entire meal" : "Per serving") {
                        ForEach(MealItem.Field.allCases, id: \.self) { field in
                            LabeledContent(field.rawValue, value: Fmt.num(meal.perServing(field), 1))
                        }
                        if MealItem.Field.allCases.contains(where: { meal.perServing($0) == nil }) {
                            Text("A dash means at least one ingredient is missing that value.").font(.footnote)
                        }
                    }
                }
                Section("Ingredients") {
                    ForEach($meal.ingredients) { $item in ItemRow(item: $item) }
                        .onDelete { meal.ingredients.remove(atOffsets: $0) }
                    Button("Add ingredient", systemImage: "plus") { meal.ingredients.append(MealItem(item: "")) }
                        .disabled(meal.ingredients.count >= 30)
                    if !recent.isEmpty {
                        Menu("Add recent food", systemImage: "clock") {
                            ForEach(recent.prefix(20)) { food in
                                Button(food.item) {
                                    var draft = MealDraft()
                                    draft.items = meal.ingredients
                                    if draft.addFromLibrary([food], mealType: nil) { meal.ingredients = draft.items }
                                }
                            }
                        }
                        .disabled(meal.ingredients.count >= 30)
                    }
                }
                if let problem { Text(problem).foregroundStyle(LogColor.critInk) }
            }
            .navigationTitle(meal.batchServings == nil ? "Saved meal" : "Recipe")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        meal.name = meal.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        do { try save(meal); dismiss() }
                        catch { problem = "Couldn’t save this meal on the phone. Please retry." }
                    }
                    .disabled(!meal.valid)
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { MLKeyboard.dismiss() }
                }
            }
        }
    }
}
