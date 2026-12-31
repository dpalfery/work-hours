import Foundation
import HoursCore
import Observation
import RuleDrafting

/// Editable state for one rule in the rules tab. Keeps saving blocked while there are problems.
@MainActor
@Observable
public final class RuleEditorModel {
    public let vocabulary: RuleVocabulary
    public let isNew: Bool

    public private(set) var state: RuleEditingState
    public private(set) var isDrafting = false
    public private(set) var draftError: String?
    public private(set) var isPreviewing = false
    public private(set) var preview: RulePreview?
    public private(set) var previewError: String?

    @ObservationIgnored private var previewGeneration = 0

    public init(form: RuleForm, vocabulary: RuleVocabulary, isNew: Bool) {
        self.vocabulary = vocabulary
        self.isNew = isNew
        self.state = RuleEditingState(form: form, vocabulary: vocabulary)
    }

    public convenience init(draft: RuleDraft, vocabulary: RuleVocabulary, isNew: Bool = true) {
        self.init(form: RuleForm(rule: draft.rule), vocabulary: vocabulary, isNew: isNew)
        apply(draft: draft)
    }

    public var form: RuleForm { state.form }
    public var assumptions: [String] { state.assumptions }
    public var draftProblems: [String] { state.draftProblems }
    public var blockingProblems: [String] { state.blockingProblems }
    public var validatorProblems: [String] { state.validatorProblems }
    public var canSave: Bool { state.canSave }

    public func update(_ transform: (inout RuleForm) -> Void) {
        var updated = state.form
        transform(&updated)
        state.update(form: updated)
        preview = nil
        previewError = nil
    }

    public func set<Value>(_ keyPath: WritableKeyPath<RuleForm, Value>, to value: Value) {
        update { $0[keyPath: keyPath] = value }
    }

    public func toggleDay(_ day: Weekday) {
        update { form in
            if form.days.contains(day) {
                form.days.remove(day)
            } else {
                form.days.insert(day)
            }
        }
    }

    public func addStep() {
        let code = vocabulary.codes.first(where: \.active)?.code ?? vocabulary.codes.first?.code ?? ""
        update { $0.steps.append(RuleForm.Step(code: code, maxHoursPerDay: nil)) }
    }

    public func removeStep(id: UUID) {
        update { $0.steps.removeAll { $0.id == id } }
    }

    public func updateStep(id: UUID, _ transform: (inout RuleForm.Step) -> Void) {
        update { form in
            guard let index = form.steps.firstIndex(where: { $0.id == id }) else { return }
            transform(&form.steps[index])
        }
    }

    public func apply(draft: RuleDraft) {
        var form = RuleForm(rule: draft.rule)
        if !isNew {
            form.id = state.form.id
            form.enabled = state.form.enabled
        }
        state = RuleEditingState(form: form, vocabulary: vocabulary, assumptions: draft.assumptions,
                                 draftProblems: draft.problems, editedSinceDraft: false)
        preview = nil
        previewError = nil
    }

    public func draft(sentence: String, using ruleModel: any RuleModel) async {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            draftError = "Describe the rule in a sentence first."
            return
        }
        isDrafting = true
        draftError = nil
        defer { isDrafting = false }
        do {
            let result = try await RuleDrafter(model: ruleModel).draft(text, vocabulary: vocabulary)
            apply(draft: result)
        } catch {
            draftError = error.localizedDescription
        }
    }

    public func candidateRules(existing: [Rule]) -> [Rule] {
        RuleOrdering.upsert(state.form.rule, in: existing, insertingAtTop: isNew)
    }

    /// Recalculates the preview on the last unconfirmed days without saving anything.
    public func refreshPreview(using model: AppModel, existingRules: [Rule], dayLimit: Int = 14) async {
        previewGeneration += 1
        let generation = previewGeneration
        let candidates = candidateRules(existing: existingRules)
        let days = RulePreviewDays.lastUnconfirmed(from: model.dayResults, count: dayLimit)
        guard !days.isEmpty else {
            preview = RulePreview(days: [], before: [:], after: [:])
            previewError = nil
            isPreviewing = false
            return
        }
        isPreviewing = true
        do {
            let result = try await model.preview(rules: candidates, days: days)
            guard generation == previewGeneration else { return }
            preview = result
            previewError = nil
            isPreviewing = false
        } catch {
            guard generation == previewGeneration else { return }
            previewError = error.localizedDescription
            isPreviewing = false
        }
    }
}
