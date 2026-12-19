package translate

import "github.com/solotubeapp/solo-tube/backend/internal/segment"

// Prompt version E (chosen by Quoc on 2026-12-18 after the blind demo): the whole
// transcript is given as context, only a 50-cue chunk is translated per call, and the
// model echoes each English line next to its translation so a shifted line is caught.

// PromptVersion is stored with every translation track so tracks can be redone in bulk
// when the prompt or model changes.
const PromptVersion = "E3"

// PromptVersionLong is the prompt of the long (two-line) cut.
const PromptVersionLong = "E3L"

// langRules holds target-language specific style rules. Languages without an entry
// use the generic rules only.
var langRules = map[string]string{
	"vi": `- Pronouns: pick one consistent voice for the speaker for the whole video (vlog talking to camera: "mình" / "các bạn"; documentary narration: neutral, avoid unnecessary pronouns). Never switch mid-video.
- Currency like "$599" becomes "599 đô". Translate well-known place names the usual Vietnamese way (Mesopotamia -> Lưỡng Hà).
- Technical terms: use the term Vietnamese tech/science media actually use; if there is none, keep the English term.`,
}

var langNames = map[string]string{
	"vi": "Vietnamese", "ja": "Japanese", "ko": "Korean", "th": "Thai", "id": "Indonesian", "zh": "Simplified Chinese",
}

// LangName returns the English name of a BCP-47 language code.
func LangName(code string) string {
	if n, ok := langNames[code]; ok {
		return n
	}
	return code
}

const translateSystem = `You are a professional English-to-{{LANG}} subtitle translator for a language-learning app. {{LAYOUT}}

Rules:
1. Read the WHOLE transcript first for context, then translate only the cues you are asked for. Return exactly one item for every requested id, same ids, same order. Never merge, split, skip or add cues. If an English cue is only half a sentence, translate that half so it still reads naturally and joins smoothly with the next cue.
2. Natural, spoken {{LANG}} as a skilled human subtitler would write it, not word-for-word. Keep the speaker's tone (casual vlog vs. documentary narration). Use idioms people actually say.
3. {{LENGTH}} Drop filler words ("you know", "like", "um") when they add nothing.
4. Keep proper names, brands, product names and model numbers as in English. Keep numbers and units as spoken.
5. Before answering, re-read your lines as an editor: fix awkward phrasing, keep terms and pronouns consistent, and check that each line matches ITS English cue (not the previous or next one).
{{LANG_RULES}}

Output ONLY a JSON array, no commentary: [{"id": 12, "en": "<the English cue copied exactly>", "tr": "<translation>"}, ...]`

// styleText fills the parts of the translate prompt that differ between the short
// (bilingual, one line) and the long (one language, up to two lines) cut.
func styleText(style segment.Style) (layout, length string) {
	if style == segment.Long {
		return "Learners watch the video with either the English or your {{LANG}} subtitle (they can switch at any moment), so every {{LANG}} line must match its own English cue: same meaning, same position.",
			"Keep it easy to read: at most two short lines (about 80 characters) and never more than about 1.3x the English character count. Keep every piece of meaning; do not shorten by leaving information out."
	}
	return "Learners watch the video with the English line on top and your {{LANG}} line underneath, so every {{LANG}} line must match its own English cue: same meaning, same position.",
		"Keep it short enough to read at a glance: one line, ideally under 50 characters and never more than about 1.3x the English character count. Prefer the shortest natural wording that keeps the meaning."
}

const translateUser = `Video: "{{TITLE}}" by {{CHANNEL}}.

Full transcript for context (id | start seconds | English):
{{TRANSCRIPT}}
{{DONE}}
Translate ONLY these cue ids into {{LANG}}: {{FIRST}} to {{LAST}} ({{COUNT}} cues).`

const reviewSystem = `You are the senior editor of {{LANG}} subtitles for a language-learning app. You get English cues with their {{LANG}} translation. Find ONLY real problems:
- wrong meaning or a mistranslated idiom,
- a line that belongs to the previous or next cue (shifted),
- missing information that changes the meaning,
- English left untranslated (except names, brands, accepted technical terms),
- a pronoun or term that is inconsistent with the rest of the video.
Do not rewrite lines that are already correct and natural. Style preferences are not problems.

Output ONLY a JSON array of fixes, possibly empty: [{"id": 12, "tr": "<corrected translation>", "why": "<short reason in English>"}]`

const reviewUser = `Video: "{{TITLE}}" by {{CHANNEL}}.

Cues (id | English => {{LANG}}):
{{PAIRS}}`
