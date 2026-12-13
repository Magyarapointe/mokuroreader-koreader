# Changelog

All notable changes to the Mokuro Reader plugin will be documented in this file.

## [Unreleased]

### Added
- Non-touch device support: starting KOReader's text selection crosshairs on a mokuro page outlines a speech bubble. Left/Right move along the row and wrap to the next/previous row, Up/Down move to the nearest bubble above/below, Press opens the OCR text, Back leaves and Menu opens the reader menu
- "Mokuro: select speech bubble" action for Hotkeys, Gestures and Profiles
- Crosshairs selection in the OCR popup that jumps from character to character; with KOReader's Japanese plugin enabled the selection expands to the longest dictionary word
- Catalog: genre filter next to search and sort
- Catalog: downloads can be aborted from the progress dialog; progress shows downloaded / total size and speed

### Changed
- The OCR popup uses the default font set for books and is only as tall as its text
- Downloads go into the folder you are browsing (no per-series subfolder); a fixed folder is still available in the download folder setting
- Downloaded files are named "<series title> <volume number>" (e.g. "Azumanga Daioh 01"), following the title language setting
- Downloaded volumes are labelled "Downloaded"
- Download progress uses the same progress bar dialog as KOReader's updater
- Catalog entries moved to the Tools tab; reading settings moved to the Document tab and only show while reading a book
- Opening a volume from the catalog closes the catalog

### Fixed
- The download confirmation dialog no longer stays on screen over the progress bar
- Home exits the book from bubble selection and the OCR popup
- Catalog icons use glyphs from KOReader's bundled symbols font (the emoji showed as boxes) and volume info is no longer dimmed
- No "Loaded N pages" message when opening a book

## [7.1.0] - 2025-11-23

### Added
- **PERSISTENT POPUP!** The mokuro popup now stays open after dictionary lookup
- Look up multiple words in the same speech bubble without retapping
- Works like footnotes: popup stays underneath while dictionary opens on top
- Simply tap outside the popup to close it when done
- Makes studying much more efficient - no need to retap the bubble for each word

## [6.0.0] - 2025-11-10 - STABLE RELEASE 🎉

### Added
- **PERFECT TEXT SELECTION FOR JAPANESE!** Character-by-character precision
- Added padding spaces at start of text to make first character easily selectable
- Full dictionary integration with automatic CJK space removal

### Summary
This version provides fully working text selection with dictionary integration:
- ✅ Tap speech bubbles to see OCR text in bottom popup
- ✅ Hold and drag to select Japanese text character-by-character
- ✅ Release to open dictionary with selected word (CJK spaces automatically removed)
- ✅ All text selection edge cases handled properly
- ✅ First character is now easily selectable with padding

### Technical Highlights (v5.3 → v6.0 journey)
- v5.3: Fixed callback signature and widget creation order
- v5.4: Switched to ScrollTextWidget (proper KOReader widget)
- v5.5: Fixed access to internal TextBoxWidget methods
- v5.6: Fixed closure variable capture (ui and mokuro_popup)
- v6.0: Added text padding for first character selection

## [1.1.2] - 2025-11-09

### Fixed
- Fixed crash: Added missing `Device` require statement
- Popup now displays correctly

## [1.1.1] - 2025-11-09

### Fixed
- **TEXT SELECTION NOW WORKS!** 🎉
- Switched from `ScrollTextWidget` to `ScrollHtmlWidget` (same as footnotes)
- Text is now properly selectable with hold gesture
- Dictionary lookup works correctly on selected words
- Clear highlight after dictionary closes

### Technical
- Uses `ScrollHtmlWidget` instead of `ScrollTextWidget`
- Converts plain text to HTML with proper escaping
- `HoldReleaseText` event with callback for text selection
- Same selection mechanism as KOReader's footnotes

## [1.1.0] - 2025-11-09

### Changed
- **NEW POPUP STYLE**: Replaced DictQuickLookup with footnote-style popup (inspired by KOReader's footnote display)
- Popup now appears at bottom of screen (1/3 height) like footnotes
- Much cleaner interface - **NO MORE UNWANTED BUTTONS!** 🎉
- Text selection works exactly like in footnotes
- Tap outside the popup (above it) to close

### Technical
- Uses `ScrollTextWidget` instead of `DictQuickLookup`
- Popup wrapped in `BottomContainer` for proper positioning
- Simpler gesture handling (tap-to-close outside popup area)
- Same text selection and dictionary integration as before

## [1.0.1] - 2025-11-09

### Fixed
- Documentation: Corrected menu location (Navigation, not Tools)
- Added `sorting_hint = "tools"` to _meta.lua

## [1.0.0] - 2025-11-09

### Added
- Initial release of Mokuro Reader plugin for KOReader
- Automatic detection of mokuro-processed CBZ files
- Tap zones on text bubbles for OCR text display
- Integration with KOReader's dictionary system
- DictQuickLookup widget for text display with word selection
- Font size adjustment (Small, Medium, Large, Extra Large)
- Support for all ZIP compression types via ffi/archiver
- Cross-platform compatibility (Kindle, Kobo, PocketBook, Android, Linux, Mac)

### Technical Implementation
- Uses `ffi/archiver` for reliable CBZ reading on all platforms
- Coordinate conversion from mokuro JSON to screen coordinates
- Touch zone registration system for precise tap detection
- JSON parsing with rapidjson
- G_reader_settings integration for font size preferences

### Known Limitations
- Buttons in dictionary popup cannot be hidden (tweak_buttons_func not supported in some KOReader versions)
- Some older KOReader versions may not support all features

## Future Improvements

### Planned for v1.1.0
- [ ] Hide dictionary popup buttons (if/when KOReader support improves)
- [ ] Custom popup design without dependency on DictQuickLookup
- [ ] Page navigation from popup
- [ ] Highlight current text bubble

### Planned for v1.2.0
- [ ] Support for multiple .mokuro files in one CBZ
- [ ] Text-to-speech integration
- [ ] Export OCR text to notes
- [ ] Statistics (pages read, words looked up)

### Planned for v2.0.0
- [ ] Real-time mokuro processing (optional)
- [ ] Custom OCR engine integration
- [ ] Reading progress tracking
- [ ] Sync with external services
