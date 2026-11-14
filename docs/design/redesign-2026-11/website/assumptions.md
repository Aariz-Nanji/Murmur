# Murmur website: assumptions

Each assumption stands in for an answer only the owner can give. Each names what it rests on and what changes if it is wrong.

| # | Assumption | Rests on | If wrong |
|---|---|---|---|
| 1 | The first audience is university and sixth-form students; professionals are named once, through meetings, and not marketed to. | PRODUCT.md, "Users" | A professional page and meeting-first copy get added. |
| 2 | The site may say "The audio never leaves your device" as a present-tense fact, and the privacy page says the permanent promise is undecided. | PRODUCT.md, "Data flow today" and "Open decisions"; the two Info.plist permission strings already make this promise | If audio backup ships, the hero line, the privacy section and the privacy page change before release. |
| 3 | The site names the AI provider (OpenAI by default, Anthropic configurable). | backend/README.md, model routing | If the owner prefers not to name a provider, the privacy page says "a third-party AI provider" and links the policy. |
| 4 | There is no public distribution yet. Every download action is a placeholder. No App Store badge is used, because nothing is on the App Store. | PRODUCT.md, "Targets": Mac is ad-hoc signed, no Developer ID | Placeholders become real links and the actions get their final labels. |
| 5 | No price is shown anywhere, and "free" is not claimed for the notes product. | PRODUCT.md, "Absences that must not be invented" | A price or "Free while in beta" line is added to Download. |
| 6 | "Source code (MIT)" is listed in the footer, because the repository's LICENSE is MIT. | LICENSE | Removed if the repository is not to be public. |
| 7 | NotebookLM and Google Docs export are not mentioned. | Notes-to-Google-Docs spec: designed, not built | Added to "How it works" step 3 once it ships. |
| 8 | The web library is not mentioned and there is no sign-in link. | PRODUCT.md, "Web front end: not built"; v1 has no accounts | A Sign in link joins the nav when accounts exist. |
| 9 | The Mac library window is mentioned only on the Download page, as "on its way". | Mac library window spec: in progress | Promoted to the home page once shipped. |
| 10 | Transcription that finishes in a pocketed, locked phone is not claimed. Recording with the screen locked is. | Screen-off transcription spec: background transcription is not built; the `audio` background mode is | "It finishes transcribing in your pocket" is added once BGContinuedProcessingTask ships. |
| 11 | British English, "maths", matching the product docs. | PRODUCT.md and backend README spelling | A US-English variant for /us. |
| 12 | The sample note is synthetic and labelled as a sample wherever it appears. | Honesty rules for this redesign | Replaced with a real note the owner approves for publication. |
| 13 | The website itself carries no third-party analytics or tracking. This is a recommendation, not a claim made on the page. | The product's privacy positioning; no site exists yet | If analytics are added, the privacy policy names them. |
| 14 | The publisher name in the footer and policy is a placeholder. | No company or owner name in the docs | Filled in before launch. |
| 15 | Visual identity is new. The archived "Murmur Ui" file, its terracotta palette and Figtree/Inter were not consulted. | Redesign brief | n/a |
| 16 | Dark mode for the site is designed per direction in the build, not drawn here. | WCAG 2.2 AA commitment; scope of this round | A dark artboard per chosen direction is added in the next round. |

| 17 | Direction D's sample folders use the canonical tints from the desktop brief (maths slate, science moss, history clay, english tan, economics sage, computer science rose, careers unfiled). | docs/design/redesign-2026-11/desktop/brief.md | The sample cards are recoloured; the layout is unchanged. |
| 18 | Google Sans Flex can be licensed and self-hosted for the website. | It renders in Paper; licence terms not checked | Fall back to Outfit for the web build. |

## Questions for the owner

1. Is "audio stays on the device" a commitment the site may promise permanently?
2. How will each app be distributed, and when?
3. Is there a price?
4. Who is the publisher?
5. Mention NotebookLM before it ships, or not?
