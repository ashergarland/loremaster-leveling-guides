Loremaster Leveling Guides - framework source (GPL-3.0-only)

The version is in addon/LoremasterLevelingGuides/LoremasterLevelingGuides.toc.
That folder contains the exact runtime from the player ZIP. No compiler,
private guide repository, network access or build step is required to edit or run it.
Edit Lua, XML and TOC directly. With WoW closed, copy LoremasterLevelingGuides
into the Retail Interface/AddOns directory. Back up previous copies outside
AddOns; do not load both versions together. Leave saved data untouched.
The official guide content is not part of this source archive. To use those
guides, retain LoremasterLevelingGuides_OfficialGuides from the matching player ZIP.

See LICENSE, LICENSE-EXCEPTION.md and addon/LoremasterLevelingGuides/THIRD_PARTY.md.
The GPL registration templates for the companion are in
tools/retail/gen/lib/lua.js. The generated registration calls are also
readable Lua in the player ZIP. Guide terms do not restrict this code.

Optional artwork regeneration: work in a fresh extracted source directory,
not the game folder. Run these commands from its root. Use Node 24 for
glyphs/navigation, Python 3 with Pillow, numpy and resvg-py for Retail art.

node -e "for (const n of ['nav','ui','skins','travel']) require('./tools/media/'+n).generate('art',{includeFontArt:false})"
python tools/retail/media/skins.py
python tools/retail/media/leveling_cards.py

The Node command renders upstream textures to art/Media. Replace only the
matching UI and Nav files under addon/LoremasterLevelingGuides/UI/Media; do not install
the other upstream outputs. The Python scripts write Skins and Browser in
that same addon media directory, using the original concepts.png sheet and
the SVG landscapes in docs/retail/guide-picker.html. Renderer versions may
affect pixel rounding. The shipped TGA files are included for comparison.
