# Interface localization

Glyvox ships the interface languages listed in `Config/languages.json`: English
(source), Spanish (es), Japanese (ja), Simplified Chinese (zh-Hans) and
Traditional Chinese (Taiwan, zh-Hant). The workflow and rules are in
the Localization section of `CLAUDE.md`. This file summarizes each language's
conventions; the term lists are `Config/glossaries/<code>.json` (zh-Hans and
zh-Hant keep their terms in the catalogs and the rules in `CLAUDE.md`).

The es and ja catalogs were machine-drafted, checked against
Default and Larger renders of every page, and reviewed once more for wording. None
has had a native speaker's review yet.

## Workflow

1. Build Debug, then `python3 scripts/localization.py sync`.
2. `python3 scripts/localization.py export <code> <file>` for each language: the
   untranslated keys with English, comments and es/ja/zh-Hant references.
3. Translate with that language's glossary, keeping placeholders and
   `${applicationName}`; counts may use plural `variations`.
4. `python3 scripts/localization.py import <code> <file> --dry-run`, then without
   `--dry-run`, then `check`.
5. Render each language you changed at Default and Larger text size and fix
   truncation with shorter strings or layout changes.

## Sentences both apps show

GlyvoxCore's catalog serves the Mac and the iPhone app. A Core sentence that names a
page, button or setting only the Mac has ("Choose another model in Models") carries an
`iphone` device variation beside `other`, in English and every language: the Mac reads
`other`, the iPhone its own page names ("in Glyvox Settings → Speech model", since
the keyboard shows it over other apps, where Settings alone means the iPhone's). Swift code and
keys stay the same. `localization.py import` replaces only `other`; edit the `iphone`
form in the catalog. `LocalizationCatalogTests` fails on a new sentence that names a Mac
page without one.

## Conventions

| Language | Address | Buttons and titles | Quotes | Notes |
|---|---|---|---|---|
| Spanish | tú | sentence case | “…” | Ajustes, Llavero, portapapeles; endpoint stays English |
| Japanese | です／ます | — | 「…」 | モード for profile, matching 模式; half-width space between Japanese and Latin text |
| Simplified Chinese | 你 | — | “…” | 本地 or 设备端 before a noun (本地模型), 本机 only for the place (留在本机); 边栏, 输入框, 发言人, 点按; 发送 is pressing Return in the other app, so delivery is 输出 |

Keycap and key names (Control, Option, Return, Esc, fn), model, provider and
product names are never translated. One exception: Simplified Chinese writes Apple
Intelligence as macOS does, Apple 智能, with no space before the next Chinese
character. History, logs and commands keep the English name in every language, as they
do for the other words Glyvox puts into an engine's name, such as Default model
(`EngineNameWord`, AD-463).

## Known gaps

- Native-speaker review of every machine-drafted catalog.
- Built-in profile instructions and prompts stay English by design.
