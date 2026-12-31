---
id: features/5-ai-models
title: 5. Choice of AI model
doc-type: requirements
status: draft
component: RuleDrafting
owner: 'dave'
last-reviewed: 2026-12-31
---

# 5. Choice of AI model

**Status:** Planned, decisions made. Follows 2.

## Where AI is used today

In one place: "Describe a rule" in Settings turns a sentence into a rule, with Apple's on-device model (`Sources/RuleDrafting/AppleRuleModel.swift`).
The model only picks projects, codes and the action. Plain code reads days, times and caps, compares the draft with the sentence, and blocks
saving when a word was not understood. Hours are always worked out by plain code. The readers for AI tools only read those tools' session files; they call no model.

## What we want

- Apple's on-device model is the default: free, private, no setup. It needs macOS 26 and Apple Intelligence.
- The user can add a model of their own, on this Mac, on their network or online, through either of two styles:
  - **OpenAI-compatible**: `/v1/chat/completions`, as offered by LM Studio, Ollama, llama.cpp, LiteLLM and most services;
  - **Anthropic-style**: `/v1/messages`.
- Settings gets an "AI" tab: style, address, key, **Connect**, model, **Test**, and the choice below.
- **Connect** asks the endpoint for its models (`/v1/models` in both styles) and fills the list. A model name can be typed when an endpoint has no list.
- The address must be `https`. Plain `http` is accepted only for this Mac itself (`localhost`), as for sync, because that traffic never leaves it.
- Which endpoint to use, local or online, is the user's decision. The app does not block or prefer any.

| Choice | What happens |
|---|---|
| Apple's model (default) | Everything stays on this Mac |
| My model | Every AI task uses it |
| Apple first, then my model | My model is asked only when Apple's draft has problems or Apple's model is not available |
| Off | Rules are made with the form |

## Do we need tiers?

Not one per task. Two levels are enough, **everyday** (Apple's model) and **strong** (the user's model), because the app can tell when the small one failed: the checks
already list what is wrong with a draft. A new task says which level it starts at; nobody has to assign models to tasks.

| Task | Level | State |
|---|---|---|
| Sentence to rule | Everyday, then strong if the checks fail | Exists |
| Suggest a project for unclear time | Everyday, then strong | Planned: [feature 6](6-ai-suggestions.md) |
| Timecard comment for a day or week | Strong | Idea |
| Notes in a layout the app cannot read | Strong | Idea; configuration comes first |

## Rules

- AI only suggests. The same checks run whichever model answered, and the user saves.
- Hours never depend on a model, so both Macs always agree.
- The AI tab says what is sent. For a rule: the sentence, and the names of projects and codes. A task that would send more, such as titles or notes, asks separately.
- The screen shows whether the address is this Mac, the local network or the internet.
- The key lives in the Keychain, never in the setup file, sync, logs or errors. The model settings are per Mac.
- If a model is slow, missing or answers badly, the form still works and says why.

**Done when:** the same set of test sentences has been run on Apple's model and at least one local model, no wrong rule passed the checks on either, and the results are recorded here.
