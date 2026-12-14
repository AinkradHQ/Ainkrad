# Provider marks

`Resources/Marks/` holds each provider's mark as a vector PDF (drawn as a template image), converted with rsvg-convert from the SVGs copied unchanged from the approved Settings
mockup (`Designs/rebuild/settings/assets/logos/`). They are drawn in the ink colour, never in brand colours; each
brand's own guidelines still apply to their use.

From [simple-icons](https://simpleicons.org) 16.41.0, CC0 1.0:

| Asset | simple-icons slug | Used for |
|---|---|---|
| mark-claude | claude | Claude Code |
| mark-gemini | googlegemini | Gemini CLI |
| mark-github | github | GitHub |
| mark-opencode | opencode | OpenCode |

simple-icons dropped the OpenAI mark, so Codex uses it from another package:

| Asset | Source | Licence | Used for |
|---|---|---|---|
| mark-openai | [@lobehub/icons-static-svg](https://github.com/lobehub/lobe-icons) 1.107.0, `icons/openai.svg` | MIT (© LobeHub) | Codex |
