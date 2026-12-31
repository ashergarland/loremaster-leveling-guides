# Loremaster Leveling Guides

**Level through the story. Earn Loremaster along the way.**

Loremaster Leveling Guides is a free questing addon for World of Warcraft Retail. Pick an expansion for a new alt or return to a chapter you missed. The guide follows your character's quest progress, groups nearby objectives and points you to the next step.

![Cataclysm, Pandaria and Northrend side by side](https://media.forgecdn.net/attachments/2518/99/alt-adventures-png.png)

**[CurseForge project](https://www.curseforge.com/wow/addons/loremaster-leveling-guides)** · **[Download the latest release](https://github.com/ashergarland/loremaster-leveling-guides/releases/latest)**

## For players

Install from CurseForge, or download `LoremasterLevelingGuides-<version>.zip` from the [latest release](https://github.com/ashergarland/loremaster-leveling-guides/releases/latest) and extract both folders into `World of Warcraft\_retail_\Interface\AddOns`. The package includes **Loremaster Leveling Guides** and **Loremaster Leveling Guides: Official Guides**. This repository contains only the framework source. Cloning it will not install the quest library.

Once both addons are enabled, type `/llg browse` to choose an expansion, achievement or chapter. Use `/llg settings` to customize the guide window, navigation and quest interactions.

## For developers

Each release tag matches the framework in the corresponding player package. The [runtime](addon/LoremasterLevelingGuides) is editable Lua, XML and TOC source. No compilation is needed.

| Start here | What it does |
| --- | --- |
| [Engine](addon/LoremasterLevelingGuides/Engine) | Evaluates quest state, advances steps and groups nearby actions. |
| [Nav](addon/LoremasterLevelingGuides/Nav) | Drives the waypoint arrow and map pins. |
| [Browser](addon/LoremasterLevelingGuides/Browser) and [UI](addon/LoremasterLevelingGuides/UI) | Display story choices, the active guide and settings. |
| [Packs](addon/LoremasterLevelingGuides/Packs) and [registration templates](tools/retail/gen/lib/lua.js) | Register and validate guide data. |

To test a change, start with a matching player installation. Close WoW, back up `Interface/AddOns/LoremasterLevelingGuides`, then replace that folder with `addon/LoremasterLevelingGuides` from your checkout. Keep `LoremasterLevelingGuides_OfficialGuides` in place. See [the source archive instructions](README.txt) to regenerate the artwork.

### CurseForge releases

Keep **No automatic packaging** selected on CurseForge. Build the player ZIP in the private development repo, then create a draft GitHub release from a commit that includes the [upload workflow](.github/workflows/curseforge.yml). Attach both `LoremasterLevelingGuides-<version>.zip` and its matching `-framework-source.zip` before publishing. Publishing a stable `vX.Y.Z` release from GitHub or an authenticated local `gh` session submits the unchanged player ZIP and release notes to CurseForge project `1910802` using the `CURSEFORGE_API_TOKEN` Actions secret. GitHub prereleases are not submitted.

To check or submit an existing stable release, open **Actions → Upload to CurseForge → Run workflow** on `main` and enter its tag. Leave **dry run** enabled to verify the package and Retail version without uploading. Before unchecking it, or trying again after a failed upload, check the CurseForge **Files** tab for that version, including files awaiting review. A successful upload still goes through CurseForge moderation.

## Credits and license

This independent Retail fork adapts [Polestar for WoW Forever v0.5.0.3](https://github.com/Polestar-Guides/polestar/tree/d178df706058302b341d8660d93bc5a94e835cff). Thanks to the Polestar contributors for the original guide and navigation work. The Retail version adds expansion routes, chapter selection and Warband achievement tracking.

The framework is licensed under [GPL-3.0-only](LICENSE). See [Polestar's additional permissions](LICENSE-EXCEPTION.md) and the [third-party notices](addon/LoremasterLevelingGuides/THIRD_PARTY.md). Original guide content is distributed separately from this repository. Its terms do not restrict the GPL-covered code.

This is not an official Polestar project and is not affiliated with or endorsed by Blizzard Entertainment.
