--[[
    Mokuro Reader Plugin for KOReader - VERSION 7
    Using ScrollHtmlWidget with CJK space cleanup for Japanese support
    + Dual page mode support
    + Sentence mining support for VocabBuilder and Anki plugins
    + Non-touch (D-pad / key) support: bubble selection overlay and key-driven word selection
]]--

local logger = require("logger")
local InputContainer = require("ui/widget/container/inputcontainer")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local TextViewer = require("ui/widget/textviewer")
local util = require("util")
local _ = require("gettext")

-- G_reader_settings is a global variable, no need to require it

logger.info("MokuroReader: Loading plugin module...")

local MokuroParser = require("mokuroparser")

local MokuroReader = InputContainer:extend{
    name = "Mokuro",  -- Capital M for Anki plugin compatibility (self.ui['Mokuro'])
    is_doc_only = false, -- Active in both File Manager and Reader view
    mokuro_data = nil,
    parser = nil,
    current_page = nil,
    enabled = true,
}

function MokuroReader:init()
    logger.info("MokuroReader: init() called")

    self.ui.menu:registerToMainMenu(self)
    self:onDispatcherRegisterActions()
    self.parser = MokuroParser:new()

    logger.info("MokuroReader: Parser created")

    -- Hook into document ready
    self.onReaderReady = function()
        logger.info("MokuroReader: onReaderReady triggered")
        UIManager:scheduleIn(0.5, function()
            self:checkAndLoadMokuro()
        end)
    end

    logger.info("MokuroReader: init() complete")
end

function MokuroReader:hookReaderHighlight()
    if not self.ui or not self.ui.highlight then
        logger.warn("MokuroReader: ui.highlight not found")
        return
    end

    if self._highlight_hooked then return end
    self._highlight_hooked = true

    logger.info("MokuroReader: Hooking into ReaderHighlight onTap and onHold")

    local hl = self.ui.highlight
    local orig_onTap = hl.onTap
    hl.onTap = function(hl_self, arg, ges)
        if self.mokuro_data and self.enabled and ges and ges.pos then
            logger.info(string.format("MokuroReader: Intercepted TAP at screen (%d, %d)",
                math.floor(ges.pos.x), math.floor(ges.pos.y)))
            local consumed = self:onMokuroTap(ges)
            if consumed then
                return true
            end
        end
        if orig_onTap then
            return orig_onTap(hl_self, arg, ges)
        end
    end

    local orig_onHold = hl.onHold
    hl.onHold = function(hl_self, arg, ges)
        if self.mokuro_data and self.enabled and ges and ges.pos then
            logger.info(string.format("MokuroReader: Intercepted HOLD at screen (%d, %d)",
                math.floor(ges.pos.x), math.floor(ges.pos.y)))

            -- Priority 1: Comic Panel Zoom on long-press (if enabled)
            if hl_self.panel_zoom_enabled and hl_self.onPanelZoom then
                local res = hl_self:onPanelZoom(arg, ges)
                if res then
                    logger.info("MokuroReader: Comic Panel Zoom activated on hold")
                    return true
                end
            end

            -- Priority 2: Mokuro speech bubble text popup
            local consumed = self:onMokuroTap(ges)
            if consumed then
                return true
            end

            -- Suppress fallback to KOReader's missing Tesseract OCR dialog
            logger.info("MokuroReader: Hold outside panel/bubble - suppressing Tesseract OCR error")
            return true
        end
        if orig_onHold then
            return orig_onHold(hl_self, arg, ges)
        end
    end

    logger.info("MokuroReader: ReaderHighlight hooked successfully!")
end

function MokuroReader:hookTouchZones()
    if self._touch_zones_hooked then return end
    self._touch_zones_hooked = true

    if self.ui.paging then
        local orig_paging_setup = self.ui.paging.setupTouchZones
        self.ui.paging.setupTouchZones = function(paging_self)
            orig_paging_setup(paging_self)
            if self.mokuro_data and self.enabled then
                self:hookReaderHighlight()
                self:registerTouchZones()
            end
        end
    end

    if self.ui.rolling then
        local orig_rolling_setup = self.ui.rolling.setupTouchZones
        self.ui.rolling.setupTouchZones = function(rolling_self)
            orig_rolling_setup(rolling_self)
            if self.mokuro_data and self.enabled then
                self:hookReaderHighlight()
                self:registerTouchZones()
            end
        end
    end
end

function MokuroReader:onPageUpdate()
    if self.mokuro_data and self.enabled then
        self:hookReaderHighlight()
        self:registerTouchZones()
    end
end

function MokuroReader:registerTouchZones()
    if not Device:isTouchDevice() then return end
    if not self.ui or not self.ui.registerTouchZones then
        return
    end

    logger.info("MokuroReader: Registering touch zones")

    self.ui:registerTouchZones({
        {
            id = "mokuro_tap",
            ges = "tap",
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            overrides = {
                "readerhighlight_tap",
                "readerhighlight_tap_select_mode",
                "tap_forward",
                "tap_backward",
                "readermenu_tap",
                "readermenu_ext_tap",
                "readerconfigmenu_tap",
                "readerconfigmenu_ext_tap",
            },
            handler = function(ges)
                return self:onMokuroTap(ges)
            end
        },
        {
            id = "mokuro_hold",
            ges = "hold",
            screen_zone = {
                ratio_x = 0, ratio_y = 0, ratio_w = 1, ratio_h = 1,
            },
            overrides = {
                "readerhighlight_hold",
            },
            handler = function(ges)
                return self:onMokuroTap(ges)
            end
        },
    })

    logger.info("MokuroReader: Touch zones registered!")
end

function MokuroReader:onDispatcherRegisterActions()
    Dispatcher:registerAction("mokuro_select_bubble", {
        category = "none",
        event = "MokuroSelectBubble",
        title = _("Mokuro: select speech bubble"),
        reader = true,
    })
end

function MokuroReader:registerKeyBindings()
    -- Non-touch devices with a D-pad: Press starts bubble selection.
    -- (If the Hotkeys plugin owns "Press", assign the "Mokuro: select speech bubble"
    -- action to a key there instead.)
    if Device:hasDPad() and not Device:isTouchDevice() then
        self.key_events.MokuroSelectBubble = { { "Press" } }
    end
end

function MokuroReader:unregisterKeyBindings()
    self.key_events.MokuroSelectBubble = nil
end

-- Show the bubble selector for the current page. Returns false if there is nothing to select.
function MokuroReader:showBubbleSelector()
    if not self.ui.document or not self.mokuro_data or not self.enabled then
        return false
    end
    local page_no = self.ui:getCurrentPage()
    local page_data = self.parser:getPageData(self.mokuro_data, page_no)
    if not page_data or not page_data.blocks or #page_data.blocks == 0 then
        return false
    end

    if self.bubble_selector then
        UIManager:close(self.bubble_selector)
    end
    local MokuroBubbleSelector = require("mokurobubbleselector")
    self.bubble_selector = MokuroBubbleSelector:new{ plugin = self }
    UIManager:show(self.bubble_selector)
    return true
end

function MokuroReader:onMokuroSelectBubble()
    if not self.ui.document then return false end

    if not self.mokuro_data or not self.enabled then
        UIManager:show(InfoMessage:new{
            text = _("No mokuro data loaded for this book."),
            timeout = 2,
        })
        return true
    end

    if not self:showBubbleSelector() then
        UIManager:show(InfoMessage:new{
            text = _("No text on this page."),
            timeout = 2,
        })
    end
    return true
end

-- Starting KOReader's text selection crosshairs on a mokuro page starts bubble selection instead
function MokuroReader:hookKeySelection()
    local ks = self.ui and self.ui.keyselection
    if not ks or self._keyselection_hooked then return end
    self._keyselection_hooked = true

    local orig_start = ks.startHighlightIndicator
    ks.startHighlightIndicator = function(ks_self, ...)
        if self:showBubbleSelector() then
            return true
        end
        return orig_start(ks_self, ...)
    end
end

-- Convert a mokuro block box (image pixels) to a rectangle on the screen.
-- Returns nil when the block is not visible.
function MokuroReader:getBlockScreenRect(page_data, block, page_no)
    local box = block and block.box
    if not box or #box < 4 then return nil end

    local img_w = page_data.img_width
    local img_h = page_data.img_height
    local doc_dimen = self.ui.document and self.ui.document.getNativePageDimensions
        and self.ui.document:getNativePageDimensions(page_no)
    local doc_w = (doc_dimen and (doc_dimen.w or doc_dimen.width)) or img_w
    local doc_h = (doc_dimen and (doc_dimen.h or doc_dimen.height)) or img_h

    local scale_x = (img_w and img_w > 0) and (doc_w / img_w) or 1
    local scale_y = (img_h and img_h > 0) and (doc_h / img_h) or 1

    local rect_p = Geom:new{
        x = box[1] * scale_x,
        y = box[2] * scale_y,
        w = (box[3] - box[1]) * scale_x,
        h = (box[4] - box[2]) * scale_y,
    }
    return self.ui.view:pageToScreenTransform(page_no, rect_p)
end

function MokuroReader:checkAndLoadMokuro()
    logger.info("MokuroReader: checkAndLoadMokuro() called")

    if not self.ui.document or not self.ui.document.file then
        logger.dbg("MokuroReader: No document file")
        return
    end

    local file_path = self.ui.document.file
    local ext = file_path:match("^.+%.([^.]+)$")

    if not ext or (ext:lower() ~= "cbz" and ext:lower() ~= "zip") then
        logger.dbg("MokuroReader: Not a CBZ file")
        return
    end

    logger.info("MokuroReader: CBZ detected, loading mokuro data")

    local success = self:loadMokuroData()

    if success then
        -- Ensure Comic Panel Zoom is enabled for manga
        if self.ui.highlight then
            self.ui.highlight.panel_zoom_enabled = true
        end

        -- Automatically default Japanese manga to Right-to-Left (RTL) reading order if not overridden
        if self.ui.view and not self.ui.doc_settings:has("page_direction_user_override") then
            if not self.ui.view.inverse_reading_order then
                logger.info("MokuroReader: Defaulting manga to Right-to-Left (RTL) reading order")
                self.ui.view:onToggleReadingOrder(true)
            end
        end

        -- Hook ReaderHighlight (touch taps/holds, and the crosshairs Press on non-touch
        -- devices, which KOReader delivers to ReaderHighlight as a tap/hold) and touch zones
        self:hookReaderHighlight()
        self:hookTouchZones()
        self:registerTouchZones()

        -- Key devices: bubble selection via keys
        self:registerKeyBindings()
        if not Device:isTouchDevice() then
            self:hookKeySelection()
        end
    else
        logger.dbg("MokuroReader: No mokuro data in this CBZ")
    end
end

function MokuroReader:loadMokuroData()
    local file_path = self.ui.document.file
    logger.info("MokuroReader: loadMokuroData from:", file_path)

    -- 1. Check for external sidecar .mokuro file first (e.g. Volume.mokuro or Volume.cbz.mokuro)
    local sidecar_path1 = file_path:gsub("%.[^.]+$", ".mokuro")
    local sidecar_path2 = file_path .. ".mokuro"
    local sidecar = nil

    local f1 = io.open(sidecar_path1, "r")
    if f1 then
        f1:close()
        sidecar = sidecar_path1
    else
        local f2 = io.open(sidecar_path2, "r")
        if f2 then
            f2:close()
            sidecar = sidecar_path2
        end
    end

    if sidecar then
        logger.info("MokuroReader: Found sidecar mokuro file:", sidecar)
        local sf = io.open(sidecar, "r")
        if sf then
            local content = sf:read("*a")
            sf:close()
            if content and content ~= "" then
                self.mokuro_data = self.parser:parse(content)
                if self.mokuro_data then
                    logger.info("MokuroReader: Loaded", #self.mokuro_data.pages, "pages from sidecar")
                    return true
                end
            end
        end
    end

    -- 2. Fall back to reading .mokuro file inside the CBZ archive
    -- Use KOReader's archiver module (supports all compression types)
    local Archiver = require("ffi/archiver")
    local reader = Archiver.Reader:new()

    -- Open the CBZ archive
    if not reader:open(file_path) then
        logger.warn("MokuroReader: Could not open CBZ:", reader.err or "unknown error")
        return false
    end

    -- Find the .mokuro file
    local mokuro_entry = nil
    for entry in reader:iterate() do
        if entry.path:match("%.mokuro$") and entry.mode == "file" then
            mokuro_entry = entry
            logger.info("MokuroReader: Found mokuro file:", entry.path)
            break
        end
    end

    if not mokuro_entry then
        logger.warn("MokuroReader: No .mokuro file found in CBZ")
        reader:close()
        return false
    end

    -- Read the .mokuro file content
    local content = reader:extractToMemory(mokuro_entry.path)
    reader:close()

    if not content or content == "" then
        logger.warn("MokuroReader: Could not read .mokuro file content")
        return false
    end

    -- Parse the JSON content
    self.mokuro_data = self.parser:parse(content)

    if self.mokuro_data then
        logger.info("MokuroReader: Loaded", #self.mokuro_data.pages, "pages")
        return true
    end

    return false
end

-- Function to remove spaces between CJK characters (like the patch)
local function strip_cjk_spaces(s)
    if not s then return s end
    -- Pattern matches CJK character + space + CJK character
    local pattern = "([\227-\239][\128-\191][\128-\191])%s+([\227-\239][\128-\191][\128-\191])"
    local result = s
    local count
    repeat
        result, count = result:gsub(pattern, "%1%2")
    until count == 0
    return result
end

--[[
    Calculate context from full block text and selected word
    Returns prev_context, next_context (always strings, never nil)
]]--
local function calculateContext(full_text, selected_text)
    if not full_text or not selected_text then
        return "", ""
    end

    -- Clean both texts for comparison (remove CJK spaces)
    local clean_full = strip_cjk_spaces(full_text)
    local clean_selected = strip_cjk_spaces(selected_text)

    if not clean_full or clean_full == "" or not clean_selected or clean_selected == "" then
        return "", ""
    end

    -- Find the selected text in the full text
    local start_pos, end_pos = clean_full:find(clean_selected, 1, true)

    if start_pos then
        local prev_context = ""
        local next_context = ""

        if start_pos > 1 then
            prev_context = clean_full:sub(1, start_pos - 1)
        end

        if end_pos < #clean_full then
            next_context = clean_full:sub(end_pos + 1)
        end

        logger.info("MokuroReader: calculated context")
        logger.info("  prev_context:", prev_context)
        logger.info("  next_context:", next_context)

        return prev_context, next_context
    end

    logger.warn("MokuroReader: could not find selected text in block, returning empty context")
    return "", ""
end

function MokuroReader:onMokuroTap(ges)
    if not self.mokuro_data or not self.enabled then
        return false
    end

    logger.info(string.format("MokuroReader: === TOUCH DETECTED at (%d, %d) ===", math.floor(ges.pos.x), math.floor(ges.pos.y)))

    -- Convert screen tap position to document page coordinates
    local page_pos
    if self.ui.view and self.ui.view.screenToPageTransform then
        page_pos = self.ui.view:screenToPageTransform(ges.pos)
    elseif self.ui.view and self.ui.view.getSinglePagePosition then
        page_pos = self.ui.view:getSinglePagePosition(ges.pos)
    end

    local page_no = (page_pos and page_pos.page) or self.ui:getCurrentPage()
    logger.info("MokuroReader: Target page:", page_no)

    local page_data = self.parser:getPageData(self.mokuro_data, page_no)
    if not page_data or not page_data.blocks or #page_data.blocks == 0 then
        logger.info("MokuroReader: No text blocks on page " .. tostring(page_no) .. ", passing tap through")
        return false
    end

    logger.info("MokuroReader: Page has " .. tostring(#page_data.blocks) .. " text blocks, checking hit...")
    local tapped_block = self:findBlockAtPosition(page_data, ges.pos, page_no, page_pos)
    if not tapped_block then
        logger.info("MokuroReader: Tap did not hit any block on page " .. tostring(page_no) .. ", passing tap through")
        return false
    end

    return self:showMokuroPopup(tapped_block)
end

function MokuroReader:showMokuroPopup(block)
    -- Get the text from the block
    local block_text = self.parser:getBlockText(block)

    if not block_text or block_text == "" then
        logger.warn("MokuroReader: Block has no text")
        return false
    end

    return self:showMokuroPopupWithText(block, block_text)
end

function MokuroReader:showMokuroPopupWithText(block, block_text)
    logger.info("MokuroReader: Showing text popup for block:", block_text)

    if self.mokuro_popup then
        UIManager:close(self.mokuro_popup)
        self.mokuro_popup = nil
    end

    -- CRITICAL: Capture self references before creating callbacks
    -- Inside callbacks, 'self' will be mokuro_popup, not MokuroReader!
    local ui = self.ui
    local reader = self  -- Capture MokuroReader instance
    local captured_block = block  -- Capture the block for later use
    local captured_block_text = block_text  -- Also capture the text
    local mokuro_popup  -- Forward declaration, will be set below

    -- Use ScrollTextWidget like DictQuickLookup does - it handles everything internally
    local ScrollTextWidget = require("ui/widget/scrolltextwidget")
    local BottomContainer = require("ui/widget/container/bottomcontainer")
    local FrameContainer = require("ui/widget/container/framecontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local Size = require("ui/size")
    local Blitbuffer = require("ffi/blitbuffer")
    local GestureRange = require("ui/gesturerange")
    local Geom = require("ui/geometry")
    local Device = require("device")
    local Screen = Device.screen
    local Event = require("ui/event")
    local Font = require("ui/font")

    -- Get user's preferred font size (default 48 for easy selection)
    local font_size = G_reader_settings:readSetting("mokuro_font_size") or 48

    -- Calculate dimensions (bottom 1/3 of screen like footnotes)
    local width = Screen:getWidth()
    local height = math.floor(Screen:getHeight() * 1/3)

    local padding = Size.padding.large
    local content_width = width - 2 * padding
    local content_height = height - 2 * padding

    -- Use the default font set for books (falls back to the UI font)
    local face = self:getBookFontFace(font_size)

    -- Create the popup container first (we need it as parent for text_widget)
    mokuro_popup = InputContainer:new{
        modal = false,  -- Non-modal so dictionary can open on top
    }
    self.mokuro_popup = mokuro_popup  -- Keep reference in MokuroReader too

    -- Create ScrollTextWidget (like DictQuickLookup does)
    -- ScrollTextWidget wraps TextBoxWidget internally and handles scrolling
    -- CRITICAL: dialog must point to the popup itself for proper event handling!
    -- Add padding spaces at the start to make first character selectable
    local padded_text = "  " .. block_text  -- Two spaces for easy tap on first char

    -- Crosshairs state for key-based selection (same approach as KOReader's dictionary window)
    local nt = { indicator = nil }
    local use_keys = Device:hasDPad() and not Device:isTouchDevice()
    local function createTextWidget(text_height)
        return ScrollTextWidget:new{
            text = padded_text,
            face = face,
            width = content_width,
            height = text_height,
            dialog = mokuro_popup,  -- CRITICAL: parent is the popup
            justified = false,  -- CRITICAL: no justification for better CJK selection
            para_direction_rtl = false,
            auto_para_direction = false,
            alignment = "left",
            highlight_text_selection = true,  -- Enable text selection highlighting
            paintTo = use_keys and function(widget, bb, x, y)
                ScrollTextWidget.paintTo(widget, bb, x, y)
                local rect = nt.indicator
                if rect then
                    bb:paintRect(rect.x + x, rect.y + y + rect.h / 2 - 1, rect.w, 2, Blitbuffer.COLOR_BLACK)
                    bb:paintRect(rect.x + x + rect.w / 2 - 1, rect.y + y, 2, rect.h, Blitbuffer.COLOR_BLACK)
                end
            end or nil,
        }
    end
    local text_widget = createTextWidget(content_height)
    -- Shrink the popup to the lines the text needs (no empty space below it)
    do
        local tw = text_widget.text_widget
        local needed = #tw.vertical_string_list * tw.line_height_px
        if needed > 0 and needed < content_height then
            text_widget:free()
            text_widget = createTextWidget(needed)
        end
    end

    -- Wrap in frame
    local frame = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = Size.border.window,
        padding = padding,
        margin = 0,
        text_widget,
    }

    -- Put in bottom container
    local bottom_container = BottomContainer:new{
        dimen = Screen:getSize(),
        frame,
    }

    -- Add the bottom_container to the popup we created earlier
    mokuro_popup[1] = bottom_container

    -- Look up selected text in the dictionary, with mokuro sentence context for mining.
    -- Shared by touch (hold + release) and key (Press) selection.
    local function lookupSelection(selected_text, hold_duration, dict_close_callback)
        if not selected_text or selected_text == "" then return end

        -- CRITICAL: Clean up CJK spaces before dictionary lookup!
        local cleaned_text = strip_cjk_spaces(selected_text)

        logger.info("MokuroReader: Selected text:", selected_text)
        logger.info("MokuroReader: Cleaned text:", cleaned_text)
        logger.info("MokuroReader: Block text:", block_text)

        -- Calculate context (block_text is captured in this closure)
        local prev_context, next_context = calculateContext(block_text, cleaned_text)

        -- Set ui.highlight.selected_text for VocabBuilder's "highlight" field
        if ui.highlight then
            ui.highlight.selected_text = {
                text = cleaned_text,
            }

            -- Inject our context into the highlight module
            -- VocabBuilder calls ui.highlight:getSelectedWordContext(15) to get context
            ui.highlight.getSelectedWordContext = function(self_highlight, nb_words)
                logger.info("MokuroReader: getSelectedWordContext called, returning mokuro context")
                return prev_context or "", next_context or ""
            end
        end

        -- DON'T close the popup - let the dictionary open on top of it
        -- The popup stays underneath, like with footnotes

        -- Trigger dictionary lookup
        local lookup_target = hold_duration < require("ui/time").s(3) and "LookupWord" or "LookupWikipedia"
        ui:handleEvent(
            Event:new(lookup_target, cleaned_text, nil, nil, nil, nil, dict_close_callback)
        )
    end

    if Device:isTouchDevice() then
        local range = Geom:new{
            x = 0, y = 0,
            w = Screen:getWidth(),
            h = Screen:getHeight(),
        }

        local hold_pan_rate = G_reader_settings:readSetting("hold_pan_rate")
        if not hold_pan_rate then
            hold_pan_rate = Screen.low_pan_rate and 5.0 or 30.0
        end

        self.mokuro_popup.ges_events = {
            -- Tap outside to close
            TapClose = {
                GestureRange:new{
                    ges = "tap",
                    range = Geom:new{
                        x = 0, y = 0,
                        w = Screen:getWidth(),
                        h = Screen:getHeight(),
                    },
                },
            },
            -- All three Hold events are needed for text selection to work with TextBoxWidget!
            HoldStartText = {
                GestureRange:new{
                    ges = "hold",
                    range = range,
                },
            },
            HoldPanText = {
                GestureRange:new{
                    ges = "hold_pan",
                    range = range,
                    rate = hold_pan_rate,
                },
            },
            HoldReleaseText = {
                GestureRange:new{
                    ges = "hold_release",
                    range = range,
                },
            },
        }

        -- Connect gestures to the internal TextBoxWidget of ScrollTextWidget (like DictQuickLookup does)
        -- CRITICAL: ScrollTextWidget.text_widget is the internal TextBoxWidget that has the onHold methods!
        function self.mokuro_popup:onHoldStartText(_, ges)
            return text_widget.text_widget:onHoldStartText(_, ges)
        end

        function self.mokuro_popup:onHoldPanText(_, ges)
            return text_widget.text_widget:onHoldPanText(_, ges)
        end

        function self.mokuro_popup:onHoldReleaseText(_, ges)
            -- CRITICAL: callback is the FIRST parameter, ges is the second!
            return text_widget.text_widget:onHoldReleaseText(lookupSelection, ges)
        end
    end

    function self.mokuro_popup:onTapClose()
        UIManager:close(mokuro_popup)
        return true
    end

    -- Called by KOReader's Home key handling to dismiss this window
    function self.mokuro_popup:onClose()
        UIManager:close(mokuro_popup)
        return true
    end

    -- Keys: move a cursor through the text and select words without touch
    local init_key_selection
    if use_keys then
        init_key_selection = self:setupPopupKeys(mokuro_popup, text_widget, lookupSelection, nt)
    end

    UIManager:show(mokuro_popup)
    UIManager:forceRePaint()

    if init_key_selection then
        UIManager:nextTick(init_key_selection)
    end

    return true  -- Consume the tap
end

--[[
    Key selection for the OCR popup (devices without touch). The crosshairs jump from
    character to character like in a book.
      Left / Right   previous / next character
      Up / Down      previous / next line
      Press          first press: start a selection at the crosshairs. With the Japanese
                     plugin enabled the selection is expanded to the longest dictionary word.
                     Move Left/Right to adjust it, second press: look it up
      Back           cancel an active selection, otherwise close the popup
      Page keys      scroll the text
    Returns a function that shows the crosshairs.
]]--
function MokuroReader:setupPopupKeys(popup, scroll_widget, lookup, nt)
    local Input = Device.input
    local Size = require("ui/size")
    local tw = scroll_widget.text_widget
    local FIRST_CHAR = 3  -- popup text starts with two padding spaces
    local cursor = FIRST_CHAR
    local anchor = nil    -- set while a selection is active
    local ui = self.ui

    local function charCount()
        if tw._xtext then return #tw._xtext end
        return #tw.charlist
    end

    local function textRange(first, last)
        if tw._xtext then return tw._xtext:getText(first, last) end
        return table.concat(tw.charlist, "", first, last)
    end

    local function refresh()
        UIManager:setDirty(popup, function()
            return "ui", tw.dimen
        end)
    end

    local function lineOf(idx)
        local _, _, screen_line = tw:_getXYForCharPos(idx)
        return screen_line + tw.virtual_line_num - 1
    end

    -- Scroll the text so the character at idx is visible
    local function scrollTo(idx)
        local _, y, screen_line = tw:_getXYForCharPos(idx)
        if y >= 0 and y < tw.text_height then return end
        local line = screen_line + tw.virtual_line_num - 1
        local max_first = math.max(1, #tw.vertical_string_list - tw.lines_per_page + 1)
        tw:free(false)
        tw.virtual_line_num = math.max(1, math.min(line, max_first))
        tw:_updateLayout()
        scroll_widget:updateScrollBar(true)
    end

    -- Centre the crosshairs on the character at idx
    local function placeCrosshairs(idx)
        local x, y = tw:_getXYForCharPos(idx)
        local nx, ny = tw:_getXYForCharPos(idx + 1)
        local w = (ny == y and nx > x) and (nx - x) or math.floor(tw.line_height_px / 2)
        local size = Size.item.height_default
        nt.indicator = Geom:new{
            x = math.floor(x + w / 2 - size / 2),
            y = math.floor(y + tw.line_height_px / 2 - size / 2),
            w = size,
            h = size,
        }
    end

    local function setHighlight(first, last)
        if first then
            local l1, l2 = lineOf(first), lineOf(last)
            tw.highlight_start_idx, tw.highlight_end_idx = first, last
            tw.highlight_start_line, tw.highlight_end_line = l1, l2
            tw.highlight_rects = tw:getXtextHighlightRects(first, last, l1, l2)
        else
            tw.highlight_start_idx, tw.highlight_end_idx = nil, nil
            tw.highlight_start_line, tw.highlight_end_line = nil, nil
            tw.highlight_rects = nil
        end
        tw:redrawHighlight()
    end

    local function update()
        scrollTo(cursor)
        if anchor then
            setHighlight(math.min(anchor, cursor), math.max(anchor, cursor))
        end
        placeCrosshairs(cursor)
        refresh()
    end

    -- Let the Japanese plugin (if enabled) expand the selection to the longest dictionary word.
    -- Positions are character indices into the popup text; the end position is exclusive.
    local function expandSelection(pos)
        local ls = ui.languagesupport
        if not (ls and ls.hasActiveLanguagePlugins and ls:hasActiveLanguagePlugins()
                and ls._findAndCallPlugin) then
            return nil
        end
        local n = charCount()
        local callbacks = {
            get_prev_char_pos = function(p) return p > 1 and p - 1 or nil end,
            get_next_char_pos = function(p) return p <= n and p + 1 or nil end,
            get_text_in_range = function(p0, p1)
                p1 = p1 or (n + 1)
                if p1 <= p0 then return "" end
                return textRange(p0, p1 - 1)
            end,
        }
        local ok, result = pcall(ls._findAndCallPlugin, ls, "ja", "WordSelection", {
            text = textRange(pos, pos),
            pos0 = pos,
            pos1 = pos + 1,
            callbacks = callbacks,
        })
        if ok and type(result) == "table" and result[1] and result[2] and result[2] > result[1] then
            return result[1], result[2] - 1
        end
        return nil
    end

    function popup:onMokuroPopupMove(args)
        if not nt.indicator then return false end
        local dx, dy = args[1], args[2]
        local new = cursor
        if dx ~= 0 then
            new = cursor + dx
        else
            local line = lineOf(cursor) + dy
            if line < 1 or line > #tw.vertical_string_list then return true end
            local x = tw:_getXYForCharPos(cursor)
            local y_target = (line - tw.virtual_line_num) * tw.line_height_px
                + math.floor(tw.line_height_px / 2)
            new = tw:getCharPosAtXY(x + 1, y_target)
        end
        new = math.max(FIRST_CHAR, math.min(charCount(), new))
        if new ~= cursor then
            cursor = new
            update()
        end
        return true
    end

    function popup:onMokuroPopupPress()
        if not nt.indicator then return false end
        if not anchor then
            -- start selection at the crosshairs
            local first, last = expandSelection(cursor)
            if first then
                anchor, cursor = first, last
            else
                anchor = cursor
            end
            update()
            return true
        end
        -- second press: look up the selection
        local first, last = math.min(anchor, cursor), math.max(anchor, cursor)
        local selected_text = textRange(first, last)
        anchor = nil
        if selected_text and selected_text ~= "" then
            lookup(selected_text, 0, function()
                -- dictionary closed: drop the selection highlight
                setHighlight(nil)
                refresh()
            end)
        end
        return true
    end

    function popup:onMokuroPopupBack()
        if anchor then
            anchor = nil
            setHighlight(nil)
            refresh()
            return true
        end
        UIManager:close(popup)
        return true
    end

    popup.key_events = popup.key_events or {}
    popup.key_events.MokuroPopupLeft  = { { "Left" },  event = "MokuroPopupMove", args = { -1, 0 } }
    popup.key_events.MokuroPopupRight = { { "Right" }, event = "MokuroPopupMove", args = { 1, 0 } }
    popup.key_events.MokuroPopupUp    = { { "Up" },    event = "MokuroPopupMove", args = { 0, -1 } }
    popup.key_events.MokuroPopupDown  = { { "Down" },  event = "MokuroPopupMove", args = { 0, 1 } }
    popup.key_events.MokuroPopupPress = { { "Press" } }
    popup.key_events.MokuroPopupBack  = { { Input.group.Back } }

    return function()
        placeCrosshairs(cursor)
        refresh()
    end
end

-- The default font for books (Typography > default font), as a UI font face
function MokuroReader:getBookFontFace(size)
    local Font = require("ui/font")
    local ok, face = pcall(function()
        local CreDocument = require("document/credocument")
        local cre = CreDocument:engineInit()
        local face_name = G_reader_settings:readSetting("cre_font") or CreDocument.default_font
        local font_path, face_index = cre.getFontFaceFilenameAndFaceIndex(face_name)
        if font_path then
            return Font:getFace(font_path, size, face_index)
        end
    end)
    if ok and face then
        return face
    end
    logger.warn("MokuroReader: could not load the default book font, using the UI font")
    return Font:getFace("cfont", size)
end

function MokuroReader:findBlockAtPosition(page_data, tap_pos, page_no, page_pos)
    local img_w = page_data.img_width
    local img_h = page_data.img_height

    local mokuro_x, mokuro_y

    if page_pos and page_pos.x and page_pos.y then
        -- Native transformed page coordinates (accounts for all zoom, crop, and pan modes)
        local doc_dimen = self.ui.document and self.ui.document.getNativePageDimensions and self.ui.document:getNativePageDimensions(page_no)
        local doc_w = (doc_dimen and (doc_dimen.w or doc_dimen.width)) or img_w
        local doc_h = (doc_dimen and (doc_dimen.h or doc_dimen.height)) or img_h

        local scale_x = (doc_w > 0) and (img_w / doc_w) or 1
        local scale_y = (doc_h > 0) and (img_h / doc_h) or 1

        mokuro_x = page_pos.x * scale_x
        mokuro_y = page_pos.y * scale_y
        logger.info(string.format("MokuroReader: Transformed tap to Mokuro coords (%d, %d) [img: %dx%d, doc: %dx%d]",
            math.floor(mokuro_x), math.floor(mokuro_y), img_w, img_h, doc_w, doc_h))
    else
        -- Fallback: screen fit
        local Screen = require("device").screen
        local screen_w = Screen:getWidth()
        local screen_h = Screen:getHeight()
        local scale = math.min(screen_w / img_w, screen_h / img_h)
        local offset_x = (screen_w - img_w * scale) / 2
        local offset_y = (screen_h - img_h * scale) / 2
        mokuro_x = (tap_pos.x - offset_x) / scale
        mokuro_y = (tap_pos.y - offset_y) / scale
        logger.info(string.format("MokuroReader: Fallback tap to Mokuro coords (%d, %d)",
            math.floor(mokuro_x), math.floor(mokuro_y)))
    end

    -- Check each block with a generous touch tolerance pad (35px in image space)
    local pad = 50
    local best_block = nil
    local best_dist = math.huge

    for i, block in ipairs(page_data.blocks) do
        local box = block.box
        if box and #box >= 4 then
            local x1, y1, x2, y2 = box[1], box[2], box[3], box[4]
            if mokuro_x >= (x1 - pad) and mokuro_x <= (x2 + pad) and
               mokuro_y >= (y1 - pad) and mokuro_y <= (y2 + pad) then
                local cx = (x1 + x2) / 2
                local cy = (y1 + y2) / 2
                local dist = (mokuro_x - cx)^2 + (mokuro_y - cy)^2
                if dist < best_dist then
                    best_dist = dist
                    best_block = block
                end
            end
        end
    end

    if best_block then
        local text = self.parser:getBlockText(best_block)
        logger.info(string.format("MokuroReader: Matched block text: '%s'", text:sub(1, 40)))
    end

    return best_block
end

function MokuroReader:addToMainMenu(menu_items)
    -- Tools tab (spanner and screwdriver): catalog browser and downloader
    menu_items.mokuro_catalog = {
        text = _("Mokuro Catalog"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("Browse Mokuro Catalog"),
                callback = function()
                    local MokuroCatalogViewer = require("mokurocatalogviewer")
                    MokuroCatalogViewer:show()
                end,
            },
            {
                text = _("Download Folder"),
                callback = function()
                    local MokuroCatalogViewer = require("mokurocatalogviewer")
                    MokuroCatalogViewer:chooseDownloadDir()
                end,
            },
            {
                text = _("Series Title Language"),
                sub_item_table = {
                    {
                        text = _("Native (Japanese)"),
                        checked_func = function()
                            return (G_reader_settings:readSetting("mokuro_title_lang") or "native") == "native"
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_title_lang", "native")
                        end,
                    },
                    {
                        text = _("English"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_title_lang") == "english"
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_title_lang", "english")
                        end,
                    },
                    {
                        text = _("Romaji"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_title_lang") == "romaji"
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_title_lang", "romaji")
                        end,
                    },
                    {
                        text = _("Folder / Original"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_title_lang") == "folder"
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_title_lang", "folder")
                        end,
                    },
                },
            },
            {
                text = _("Server URL"),
                callback = function()
                    local MokuroCatalogViewer = require("mokurocatalogviewer")
                    MokuroCatalogViewer:changeServerUrl()
                end,
            },
            {
                text = _("Refresh / Clear Catalog Cache"),
                callback = function()
                    local MokuroCatalog = require("mokurocatalog")
                    MokuroCatalog:clearCache()
                    UIManager:show(InfoMessage:new{
                        text = _("Catalog cache cleared. It will be refreshed on next browse."),
                    })
                end,
            },
        },
    }

    -- Document tab: reading settings, only while reading a book
    if not self.ui.document then return end
    menu_items.mokuro_reader = {
        text = _("Mokuro Reader"),
        sorting_hint = "typeset",
        sub_item_table = {
            {
                text = _("Reading Direction: Right-to-Left (Manga)"),
                checked_func = function()
                    return self.ui.view and self.ui.view.inverse_reading_order or false
                end,
                callback = function()
                    if self.ui.view then
                        self.ui.view:onToggleReadingOrder()
                    end
                end,
            },
            {
                text = _("Comic Panel Zoom (Hold to Zoom)"),
                checked_func = function()
                    return self.ui.highlight and self.ui.highlight.panel_zoom_enabled or false
                end,
                callback = function()
                    if self.ui.highlight then
                        self.ui.highlight.panel_zoom_enabled = not self.ui.highlight.panel_zoom_enabled
                        self.ui.doc_settings:saveSetting("panel_zoom_enabled", self.ui.highlight.panel_zoom_enabled)
                        UIManager:show(InfoMessage:new{
                            text = self.ui.highlight.panel_zoom_enabled and _("Panel Zoom enabled (long-press to zoom)") or _("Panel Zoom disabled"),
                        })
                    end
                end,
            },
            {
                text = _("Enable Mokuro"),
                checked_func = function()
                    return self.enabled
                end,
                callback = function()
                    self.enabled = not self.enabled
                    UIManager:show(InfoMessage:new{
                        text = self.enabled and _("Mokuro enabled") or _("Mokuro disabled"),
                    })
                end,
            },
            {
                text = _("Font Size"),
                sub_item_table = {
                    {
                        text = _("Medium (32)"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_font_size") == 32
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_font_size", 32)
                        end,
                    },
                    {
                        text = _("Large (48) - Default"),
                        checked_func = function()
                            local size = G_reader_settings:readSetting("mokuro_font_size")
                            return size == 48 or size == nil  -- Default
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_font_size", 48)
                        end,
                    },
                    {
                        text = _("Extra Large (64)"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_font_size") == 64
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_font_size", 64)
                        end,
                    },
                    {
                        text = _("Huge (80)"),
                        checked_func = function()
                            return G_reader_settings:readSetting("mokuro_font_size") == 80
                        end,
                        callback = function()
                            G_reader_settings:saveSetting("mokuro_font_size", 80)
                        end,
                    },
                },
            },
            {
                text = _("Status"),
                callback = function()
                    local msg = self.mokuro_data and
                        string.format(_("Loaded: %d pages"), #self.mokuro_data.pages) or
                        _("No mokuro data loaded")
                    UIManager:show(InfoMessage:new{
                        text = msg,
                    })
                end,
            },
            {
                text = _("About"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = _([[Mokuro Reader adds support for manga processed with mokuro OCR.

Tap on text bubbles to see the OCR'd text in a popup at the bottom.

Non-touch devices: start the text selection crosshairs (or use the "Mokuro: select speech bubble" action) to outline a bubble. Left/Right move along the row, Up/Down to the nearest bubble above/below, Press opens the text, Back leaves. In the text popup the crosshairs move character by character: Press to start a selection, move, and Press again to look it up.

Hold and drag your finger to select text, then release to look it up in your dictionaries.
For Japanese: Spaces between characters are automatically removed for proper dictionary lookup!

NEW: Sentence mining support! When you add words to VocabBuilder, the surrounding text from the bubble is saved as context.

Font size can be adjusted in the Mokuro Reader menu.]]),
                        timeout = 10,
                    })
                end,
            },
        },
    }
end

function MokuroReader:onCloseDocument()
    self.mokuro_data = nil
    self.current_page = nil
    self._highlight_hooked = false
    self._touch_zones_hooked = false
    self._keyselection_hooked = false
    self:unregisterKeyBindings()
    if self.bubble_selector then
        UIManager:close(self.bubble_selector)
        self.bubble_selector = nil
    end
    if self.mokuro_popup then
        UIManager:close(self.mokuro_popup)
        self.mokuro_popup = nil
    end
end

logger.info("MokuroReader: Module loaded successfully")

return MokuroReader
