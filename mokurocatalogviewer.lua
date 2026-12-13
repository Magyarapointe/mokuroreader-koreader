--[[
    MokuroCatalogViewer - Interactive catalog browser and downloader UI for KOReader
    Allows users to search, filter, sort, browse, and download manga volumes for offline reading
]]--

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local ProgressbarDialog = require("ui/widget/progressbardialog")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local socket = require("socket")
local Screen = Device.screen
local Trapper = require("ui/trapper")
local ReaderUI = require("apps/reader/readerui")
local UIManager = require("ui/uimanager")
local logger = require("logger")
local util = require("util")
local _ = require("gettext")

local MokuroCatalog = require("mokurocatalog")

local MokuroCatalogViewer = {
    catalog = nil,
    current_series_list = nil,
    active_search_query = nil,
    current_sort_mode = "title", -- 'title', 'rating', 'chars', 'volumes', 'newest'
}

-- KOReader's updater progress dialog, plus one line below the bar with downloaded / total size and speed
-- (updated together with the bar, which is throttled so e-ink isn't refreshed constantly),
-- and an abort prompt with unambiguous buttons.
local DownloadProgressDialog = ProgressbarDialog:extend{}

function DownloadProgressDialog:init()
    ProgressbarDialog.init(self)
    if self.progress_bar_visible then
        local group = self[1][1] -- the VerticalGroup inside the frame
        self.stats_line = TextWidget:new{
            text = " ",
            face = Font:getFace("smallffont"),
            max_width = Screen:getWidth() - Screen:scaleBySize(80),
        }
        -- directly below the progress bar (the bar is the last element)
        table.insert(group, self.stats_line)
    end
end

function DownloadProgressDialog:updateStats()
    if not self.stats_line then return end
    local format_size = MokuroCatalog.format_size
    local done = self.current_progress or 0
    local total = self.progress_max
    local now = socket.gettime()

    if not self.last_time then
        self.last_time, self.last_bytes = now, done
    elseif now - self.last_time >= 0.5 then
        local instant = (done - self.last_bytes) / (now - self.last_time)
        self.speed = self.speed and (0.6 * self.speed + 0.4 * instant) or instant
        self.last_time, self.last_bytes = now, done
    end

    local text = string.format("%s / %s (%d%%)",
        format_size(done), format_size(total), math.floor(done / total * 100))
    if self.speed then
        text = text .. " · " .. format_size(math.max(self.speed, 0)) .. "/s"
    end
    self.stats_line:setText(text)
end

function DownloadProgressDialog:reportProgress(progress)
    self.current_progress = progress
    return ProgressbarDialog.reportProgress(self, progress)
end

-- Only called when the bar is actually redrawn, so the text changes at the same pace
function DownloadProgressDialog:redrawProgressbar()
    self:updateStats()
    ProgressbarDialog.redrawProgressbar(self)
end

function DownloadProgressDialog:onDismiss()
    if self.dismiss_box then return true end
    self.dismiss_box = ConfirmBox:new{
        text = _("Abort the download?"),
        ok_text = _("Abort"),
        ok_callback = function()
            self.dismiss_box = nil
            if self._home_pending then UIManager:setSuspendRepaints(true) end
            UIManager:close(self)
            if self._home_pending then
                self._home_pending_callback()
            end
        end,
        cancel_text = _("Continue"),
        cancel_callback = function()
            self.dismiss_box = nil
            self._home_pending = nil
        end,
        dismissable = false,
    }
    UIManager:show(self.dismiss_box)
    return true
end
DownloadProgressDialog.onAnyKeyPressed = DownloadProgressDialog.onDismiss
DownloadProgressDialog.onTapClose = DownloadProgressDialog.onDismiss

-- Download progress: the same progress bar dialog KOReader's own updater uses.
-- One dialog per download phase (CBZ archive, then OCR metadata). Tapping / pressing a key
-- on it asks to abort; the download runs via Trapper so it can be interrupted.
local function newDownloadProgress(subtitle)
    local tracker = { dialog = nil, phase = nil }

    function tracker:update(phase, downloaded, total)
        if phase ~= self.phase then
            self:close()
            self.phase = phase
            local label = (phase == "cbz") and _("CBZ archive") or _("Mokuro OCR metadata")
            self.dialog = DownloadProgressDialog:new{
                title = string.format(_("Downloading %s…"), label),
                subtitle = subtitle,
                progress_max = (total and total > 0) and total or nil,
                refresh_time_seconds = Device:hasEinkScreen() and 3 or 1,
            }
            self.dialog:show()
            UIManager:forceRePaint()
        end
        if total and total > 0 then
            self.dialog:reportProgress(math.min(downloaded, total))
        end
    end

    function tracker:close()
        if self.dialog then
            -- closing normally must not count as the user aborting
            self.dialog.dismiss_callback = nil
            self.dialog:close()
            self.dialog = nil
        end
    end

    return tracker
end

function MokuroCatalogViewer:getCatalog()
    if not self.catalog then
        self.catalog = MokuroCatalog:new()
    end
    return self.catalog
end

-- Entry point: checks network and opens catalog
function MokuroCatalogViewer:show(force_refresh)
    local function fetch_and_display()
        local info = Notification:new{ text = _("Fetching Mokuro catalog…") }
        UIManager:show(info)
        UIManager:forceRePaint()

        local catalog = self:getCatalog()
        catalog:fetchLibrary(force_refresh or false, function(series_list, from_cache)
            UIManager:close(info)
            self.current_series_list = series_list
            catalog:setLibrary(series_list)
            if from_cache then
                UIManager:show(Notification:new{
                    text = _("Loaded catalog from offline cache"),
                    timeout = 3,
                })
            end
            self:showSeriesMenu()
        end, function(err_msg)
            UIManager:close(info)
            UIManager:show(InfoMessage:new{
                text = _("Failed to load Mokuro catalog:\n\n") .. tostring(err_msg),
            })
        end)
    end

    if NetworkMgr and NetworkMgr.runWhenOnline then
        NetworkMgr:runWhenOnline(fetch_and_display)
    else
        fetch_and_display()
    end
end

-- Filter series by search query
local function filter_series(series_list, query, catalog)
    if not query or query == "" then
        return series_list
    end

    local q = query:lower()
    local filtered = {}

    for i, s in ipairs(series_list) do
        local matched = false

        -- Check folder name
        if s.name and s.name:lower():find(q, 1, true) then
            matched = true
        end

        -- Check titles (native, romaji, english)
        if not matched and s.titles then
            for lang_k, t in pairs(s.titles) do
                if type(t) == "string" and t:lower():find(q, 1, true) then
                    matched = true
                    break
                end
            end
        end

        -- Check tag (e.g. "Upscaled")
        if not matched and s.tag and s.tag:lower():find(q, 1, true) then
            matched = true
        end

        -- Check community genres & tags
        if not matched and s.community then
            if s.community.genres then
                for gi, g in ipairs(s.community.genres) do
                    if g:lower():find(q, 1, true) then
                        matched = true
                        break
                    end
                end
            end
            if not matched and s.community.tags then
                for ti, tg in ipairs(s.community.tags) do
                    if tg:lower():find(q, 1, true) then
                        matched = true
                        break
                    end
                end
            end
        end

        if matched then
            table.insert(filtered, s)
        end
    end

    return filtered
end

-- Keep only series with the given genre
local function filter_genre(series_list, genre)
    if not genre then
        return series_list
    end
    local g = genre:lower()
    local filtered = {}
    for i, s in ipairs(series_list) do
        if s.community and s.community.genres then
            for gi, name in ipairs(s.community.genres) do
                if type(name) == "string" and name:lower() == g then
                    table.insert(filtered, s)
                    break
                end
            end
        end
    end
    return filtered
end

-- Sort series list according to mode
local function sort_series(series_list, mode, catalog)
    local sorted = {}
    for i, s in ipairs(series_list) do
        table.insert(sorted, s)
    end

    if mode == "rating" then
        table.sort(sorted, function(a, b)
            local score_a = (a.community and type(a.community.score) == "number") and a.community.score or 0
            local score_b = (b.community and type(b.community.score) == "number") and b.community.score or 0
            return score_a > score_b
        end)
    elseif mode == "chars" then
        table.sort(sorted, function(a, b)
            local ca = (type(a.total_chars) == "number") and a.total_chars or 0
            local cb = (type(b.total_chars) == "number") and b.total_chars or 0
            return ca > cb
        end)
    elseif mode == "volumes" then
        table.sort(sorted, function(a, b)
            local va = (type(a.volume_count) == "number") and a.volume_count or 0
            local vb = (type(b.volume_count) == "number") and b.volume_count or 0
            return va > vb
        end)
    elseif mode == "newest" then
        table.sort(sorted, function(a, b)
            local ma = (type(a.latest_volume_modified) == "number") and a.latest_volume_modified or 0
            local mb = (type(b.latest_volume_modified) == "number") and b.latest_volume_modified or 0
            return ma > mb
        end)
    else -- 'title' (alphabetical by formatted display title)
        table.sort(sorted, function(a, b)
            local title_a = catalog:formatSeriesTitle(a):lower()
            local title_b = catalog:formatSeriesTitle(b):lower()
            return title_a < title_b
        end)
    end

    return sorted
end

-- Display main Series List Menu
function MokuroCatalogViewer:showSeriesMenu()
    if not self.current_series_list then return end

    local catalog = self:getCatalog()
    local filtered = filter_series(self.current_series_list, self.active_search_query, catalog)
    filtered = filter_genre(filtered, self.active_genre)
    local sorted = sort_series(filtered, self.current_sort_mode, catalog)

    local item_table = {}

    -- Top toolbar items
    if self.active_search_query and self.active_search_query ~= "" then
        table.insert(item_table, {
            text = string.format(_("\u{F057} Clear search: \"%s\" (%d found)"), self.active_search_query, #sorted),
            bold = true,
            callback = function()
                self.active_search_query = nil
                self:showSeriesMenu()
            end,
        })
    else
        table.insert(item_table, {
            text = _("\u{F002} Search series (English, Romaji, Japanese, Genre)"),
            callback = function()
                self:promptSearch()
            end,
        })
    end

    table.insert(item_table, {
        text = _("\u{F02B} Genre: ") .. (self.active_genre or _("All")),
        callback = function()
            self:promptGenre()
        end,
    })

    local sort_names = {
        title = _("Title A–Z"),
        rating = _("Highest Rated"),
        chars = _("Wordiest"),
        volumes = _("Most Volumes"),
        newest = _("Recently Added"),
    }

    table.insert(item_table, {
        text = _("\u{F0DC} Sort: ") .. (sort_names[self.current_sort_mode] or _("Title A–Z")),
        callback = function()
            self:promptSort()
        end,
    })

    table.insert(item_table, {
        text = _("\u{F013} Catalog Settings"),
        callback = function()
            self:showSettingsDialog()
        end,
    })

    -- Series list entries
    for i, s in ipairs(sorted) do
        local display_title = catalog:formatSeriesTitle(s)
        local vol_count = (type(s.volume_count) == "number") and s.volume_count or 0
        local badge = string.format(_("%d vols"), vol_count)

        if s.community and type(s.community.score) == "number" then
            badge = string.format("★%.0f | %s", s.community.score, badge)
        end

        local series_item = s
        table.insert(item_table, {
            text = display_title,
            mandatory = badge,
            callback = function()
                self:showSeriesDetail(series_item)
            end,
        })
    end

    local menu_title = _("Mokuro Catalog")
    if self.active_search_query then
        menu_title = string.format(_("Mokuro: \"%s\""), self.active_search_query)
    end
    if self.active_genre then
        menu_title = menu_title .. " [" .. self.active_genre .. "]"
    end

    local menu = Menu:new{
        title = menu_title,
        item_table = item_table,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
    }
    -- replace the previous list instead of stacking another one on top
    if self.series_menu then
        UIManager:close(self.series_menu)
    end
    self.series_menu = menu
    UIManager:show(menu)
end

-- Genre filter: pick one of the genres found in the catalog
function MokuroCatalogViewer:promptGenre()
    local counts, names = {}, {}
    for i, s in ipairs(self.current_series_list or {}) do
        if s.community and s.community.genres then
            for gi, g in ipairs(s.community.genres) do
                if type(g) == "string" and g ~= "" then
                    if not counts[g] then
                        counts[g] = 0
                        table.insert(names, g)
                    end
                    counts[g] = counts[g] + 1
                end
            end
        end
    end
    if #names == 0 then
        UIManager:show(InfoMessage:new{ text = _("No genre information in the catalog.") })
        return
    end
    table.sort(names, function(a, b) return a:lower() < b:lower() end)

    local genre_menu
    local item_table = {
        {
            text = (self.active_genre == nil and "● " or "○ ") .. _("All genres"),
            callback = function()
                UIManager:close(genre_menu)
                self.active_genre = nil
                self:showSeriesMenu()
            end,
        },
    }
    for i, g in ipairs(names) do
        table.insert(item_table, {
            text = (self.active_genre == g and "● " or "○ ") .. g,
            mandatory = tostring(counts[g]),
            callback = function()
                UIManager:close(genre_menu)
                self.active_genre = g
                self:showSeriesMenu()
            end,
        })
    end

    genre_menu = Menu:new{
        title = _("Filter by genre"),
        item_table = item_table,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
    }
    UIManager:show(genre_menu)
end

-- Search Prompt dialog
function MokuroCatalogViewer:promptSearch()
    local dialog
    dialog = InputDialog:new{
        title = _("Search Mokuro Catalog"),
        input_hint = _("e.g. Yotsuba, 恋, Zombie, Romance"),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Search"),
                    is_enter_default = true,
                    callback = function()
                        local query = dialog:getInputText()
                        UIManager:close(dialog)
                        if query and query:gsub("%s+", "") ~= "" then
                            self.active_search_query = query:match("^%s*(.-)%s*$")
                        else
                            self.active_search_query = nil
                        end
                        self:showSeriesMenu()
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

-- Sort Prompt dialog
function MokuroCatalogViewer:promptSort()
    local dialog
    local sort_options = {
        { id = "title", text = _("Title A–Z") },
        { id = "rating", text = _("Highest Rated (Anilist)") },
        { id = "chars", text = _("Wordiest (Total Characters)") },
        { id = "volumes", text = _("Most Volumes") },
        { id = "newest", text = _("Recently Added / Updated") },
    }

    local buttons = {}
    for i, opt in ipairs(sort_options) do
        local is_current = (self.current_sort_mode == opt.id)
        table.insert(buttons, {{
            text = (is_current and "● " or "○ ") .. opt.text,
            bold = is_current,
            callback = function()
                UIManager:close(dialog)
                self.current_sort_mode = opt.id
                self:showSeriesMenu()
            end,
            align = "left",
        }})
    end

    dialog = ButtonDialog:new{
        title = _("Sort Series By"),
        buttons = buttons,
        shrink_unneeded_width = true,
    }
    UIManager:show(dialog)
end

-- Series Detail Menu (volumes, download all, status)
function MokuroCatalogViewer:showSeriesDetail(series)
    local catalog = self:getCatalog()
    local info = Notification:new{ text = _("Fetching series volumes…") }
    UIManager:show(info)
    UIManager:forceRePaint()

    catalog:fetchSeries(series.name, function(series_data)
        UIManager:close(info)
        self:renderSeriesDetailMenu(series, series_data.volumes or {})
    end, function(err_msg)
        UIManager:close(info)
        UIManager:show(InfoMessage:new{
            text = _("Failed to load volumes:\n\n") .. tostring(err_msg),
        })
    end)
end

-- Render the volumes menu for a series
function MokuroCatalogViewer:renderSeriesDetailMenu(series, volumes)
    local catalog = self:getCatalog()
    local display_title = catalog:formatSeriesTitle(series)
    local item_table = {}

    -- Series overview badge
    local info_parts = {}
    table.insert(info_parts, string.format(_("%d volumes"), #volumes))
    if series.total_chars and type(series.total_chars) == "number" and series.total_chars > 0 then
        table.insert(info_parts, string.format(_("%dK chars"), math.floor(series.total_chars / 1000)))
    end
    if series.community and type(series.community.score) == "number" then
        table.insert(info_parts, string.format(_("Rating: %.0f"), series.community.score))
    end

    local genres_str = ""
    if series.community and series.community.genres and #series.community.genres > 0 then
        genres_str = table.concat(series.community.genres, ", ")
    end

    table.insert(item_table, {
        text = "\u{F05A} " .. table.concat(info_parts, " | "),
        mandatory = genres_str ~= "" and genres_str or nil,
    })

    -- Check downloaded status for all volumes
    local missing_volumes = {}
    for i, v in ipairs(volumes) do
        if not catalog:isVolumeDownloaded(series.name, v.name) then
            table.insert(missing_volumes, v)
        end
    end

    -- Download All button
    if #missing_volumes > 0 then
        table.insert(item_table, {
            text = string.format(_("\u{F019} Download All Missing Volumes (%d)"), #missing_volumes),
            bold = true,
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = string.format(_("Download all %d missing volumes for:\n\n%s"), #missing_volumes, display_title),
                    ok_text = _("Download All"),
                    ok_callback = function()
                        -- start after this dialog has closed
                        UIManager:nextTick(function()
                            self:downloadBatchVolumes(series.name, missing_volumes, function()
                                -- Re-render series menu on finish
                                self:renderSeriesDetailMenu(series, volumes)
                            end)
                        end)
                    end,
                })
            end,
        })
    else
        table.insert(item_table, {
            text = _("✓ All volumes are downloaded locally!"),
            bold = true,
        })
    end

    -- Individual volumes list
    for idx, v in ipairs(volumes) do
        local is_dl, cbz_path, mokuro_path = catalog:isVolumeDownloaded(series.name, v.name)
        local vol_name = v.name
        local page_str = (type(v.page_count) == "number" and v.page_count > 0) and string.format(_("%d pgs"), v.page_count) or _("Download")
        local badge = is_dl and _("Downloaded") or page_str

        local vol_entry = v
        table.insert(item_table, {
            text = vol_name,
            mandatory = badge,
            bold = not is_dl,
            callback = function()
                if is_dl then
                    self:promptDownloadedVolumeAction(series.name, vol_entry, cbz_path, function()
                        self:renderSeriesDetailMenu(series, volumes)
                    end)
                else
                    self:promptDownloadSingleVolume(series.name, vol_entry, function()
                        self:renderSeriesDetailMenu(series, volumes)
                    end)
                end
            end,
        })
    end

    local detail_menu = Menu:new{
        title = display_title,
        item_table = item_table,
        covers_fullscreen = true,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
    }
    -- replace the previous volume list instead of stacking another one on top
    if self.detail_menu then
        UIManager:close(self.detail_menu)
    end
    self.detail_menu = detail_menu
    UIManager:show(detail_menu)
end

-- Action prompt when tapping an already downloaded volume
function MokuroCatalogViewer:promptDownloadedVolumeAction(series_name, volume, cbz_path, on_change)
    local dialog
    dialog = ButtonDialog:new{
        title = volume.name,
        buttons = {
            {{
                text = _("\u{F02D} Open in Reader"),
                bold = true,
                callback = function()
                    UIManager:close(dialog)
                    self:closeCatalog()
                    ReaderUI:showReader(cbz_path)
                end,
            }},
            {{
                text = _("\u{F021} Re-download (Overwrite)"),
                callback = function()
                    UIManager:close(dialog)
                    self:downloadSingleVolumeWithProgress(series_name, volume.name, on_change)
                end,
            }},
            {{
                text = _("Cancel"),
                callback = function()
                    UIManager:close(dialog)
                end,
            }},
        },
        shrink_unneeded_width = true,
    }
    UIManager:show(dialog)
end

-- Prompt before downloading a single volume
function MokuroCatalogViewer:promptDownloadSingleVolume(series_name, volume, on_finish)
    UIManager:show(ConfirmBox:new{
        text = string.format(_("Download volume:\n\n%s"), volume.name),
        ok_text = _("Download"),
        ok_callback = function()
            -- start after this dialog has closed
            UIManager:nextTick(function()
                self:downloadSingleVolumeWithProgress(series_name, volume.name, on_finish)
            end)
        end,
    })
end

-- Close every catalogue screen (used when a volume is opened in the reader)
function MokuroCatalogViewer:closeCatalog()
    for i, name in ipairs({ "detail_menu", "series_menu" }) do
        if self[name] then
            UIManager:close(self[name])
            self[name] = nil
        end
    end
    -- repaint now: opening a book blocks the UI, so the closed screens would otherwise stay visible
    UIManager:forceRePaint()
end

-- Show newly downloaded files in the file manager
function MokuroCatalogViewer:refreshFileManager()
    local ok, FileManager = pcall(require, "apps/filemanager/filemanager")
    if ok and FileManager.instance and FileManager.instance.file_chooser then
        FileManager.instance.file_chooser:refreshPath()
    end
end

-- Download single volume with live progress dialog (abortable)
function MokuroCatalogViewer:downloadSingleVolumeWithProgress(series_name, volume_name, on_finish)
    local catalog = self:getCatalog()
    local cancel_token = { cancelled = false }

    local connecting = InfoMessage:new{
        text = string.format(_("Downloading:\n%s\n\nConnecting to server…"), volume_name),
        timeout = 0,
        dismissable = false,
        no_refresh_on_close = true,
    }
    UIManager:show(connecting)
    UIManager:forceRePaint()

    local progress = newDownloadProgress(volume_name)

    local function close_progress()
        if connecting then
            UIManager:close(connecting)
            connecting = nil
        end
        progress:close()
    end

    local function update_progress(phase, downloaded, total)
        if connecting then
            UIManager:close(connecting)
            connecting = nil
        end
        progress:update(phase, downloaded, total)
    end

    local function on_error(err_msg)
        close_progress()
        if cancel_token.cancelled then
            UIManager:show(Notification:new{ text = _("Download cancelled") })
        else
            UIManager:show(InfoMessage:new{
                text = _("Download failed:\n\n") .. tostring(err_msg),
            })
        end
        if on_finish then on_finish() end
    end

    -- Trapper:wrap lets the transfer run in a subprocess that the progress dialog can abort
    Trapper:wrap(function()
        local ok, err = pcall(function()
            catalog:downloadVolume(series_name, volume_name, update_progress, function(cbz_path, mokuro_path)
                close_progress()
                self:refreshFileManager()
                UIManager:show(ConfirmBox:new{
                    text = string.format(_("Download complete!\n\n%s\n\nWould you like to open it now?"), volume_name),
                    ok_text = _("Open in Reader"),
                    cancel_text = _("Stay in Catalog"),
                    ok_callback = function()
                        self:closeCatalog()
                    ReaderUI:showReader(cbz_path)
                    end,
                    cancel_callback = function()
                        if on_finish then on_finish() end
                    end,
                })
            end, on_error, cancel_token, function() return progress.dialog end)
        end)
        if not ok then
            logger.err("MokuroCatalogViewer: download error:", err)
            on_error(err)
        end
    end)
end

-- Batch download multiple volumes sequentially (abortable)
function MokuroCatalogViewer:downloadBatchVolumes(series_name, volume_list, on_finish)
    local catalog = self:getCatalog()
    local total_count = #volume_list
    local current_idx = 1
    local completed_count = 0
    local cancel_token = { cancelled = false }

    local starting = InfoMessage:new{
        text = string.format(_("Batch downloading %d volumes…\n\nStarting…"), total_count),
        timeout = 0,
        dismissable = false,
        no_refresh_on_close = true,
    }
    UIManager:show(starting)
    UIManager:forceRePaint()

    local progress

    local function close_progress()
        if starting then
            UIManager:close(starting)
            starting = nil
        end
        if progress then
            progress:close()
            progress = nil
        end
    end

    local function download_next()
        if cancel_token.cancelled or current_idx > total_count then
            close_progress()
            self:refreshFileManager()
            UIManager:show(InfoMessage:new{
                text = string.format(_("Batch download finished!\n\nDownloaded %d of %d volumes."), completed_count, total_count),
            })
            if on_finish then on_finish() end
            return
        end

        local vol_idx = current_idx
        local vol_name = volume_list[current_idx].name

        local function update_batch_progress(phase, downloaded, total)
            if starting then
                UIManager:close(starting)
                starting = nil
            end
            if not progress then
                progress = newDownloadProgress(
                    string.format(_("Volume %d of %d: %s"), vol_idx, total_count, vol_name))
            end
            progress:update(phase, downloaded, total)
        end

        catalog:downloadVolume(series_name, vol_name, update_batch_progress, function()
            completed_count = completed_count + 1
            current_idx = current_idx + 1
            close_progress()
            download_next()
        end, function(err_msg)
            logger.err("MokuroCatalog: Error in batch download:", vol_name, err_msg)
            current_idx = current_idx + 1
            close_progress()
            download_next()
        end, cancel_token, function() return progress and progress.dialog end)
    end

    Trapper:wrap(function()
        local ok, err = pcall(download_next)
        if not ok then
            logger.err("MokuroCatalogViewer: batch download error:", err)
            close_progress()
            UIManager:show(InfoMessage:new{
                text = _("Download failed:\n\n") .. tostring(err),
            })
            if on_finish then on_finish() end
        end
    end)
end

-- Settings Dialog
function MokuroCatalogViewer:showSettingsDialog()
    local catalog = self:getCatalog()
    local dialog
    local buttons = {
        {{
            text = _("\u{F07B} Download Folder: ") .. catalog:getDownloadDir(),
            callback = function()
                UIManager:close(dialog)
                self:chooseDownloadDir()
            end,
            align = "left",
        }},
        {{
            text = _("\u{F0AC} Series Title Language: ") .. catalog:getTitleLang():upper(),
            callback = function()
                UIManager:close(dialog)
                self:chooseTitleLang()
            end,
            align = "left",
        }},
        {{
            text = _("\u{F0C1} Server URL: ") .. catalog:getServerUrl(),
            callback = function()
                UIManager:close(dialog)
                self:changeServerUrl()
            end,
            align = "left",
        }},
        {{
            text = _("\u{F021} Refresh Catalog Cache"),
            callback = function()
                UIManager:close(dialog)
                catalog:clearCache()
                self:show(true)
            end,
            align = "left",
        }},
        {{
            text = _("Close"),
            callback = function()
                UIManager:close(dialog)
            end,
        }},
    }

    dialog = ButtonDialog:new{
        title = _("Mokuro Catalog Settings"),
        buttons = buttons,
        shrink_unneeded_width = true,
    }
    UIManager:show(dialog)
end

-- Download folder: the folder you are browsing (default) or a fixed folder
function MokuroCatalogViewer:chooseDownloadDir()
    local catalog = self:getCatalog()
    local dialog
    local fixed = G_reader_settings:readSetting("mokuro_download_dir")
    local has_fixed = fixed ~= nil and fixed ~= ""
    dialog = ButtonDialog:new{
        title = _("Download folder"),
        buttons = {
            {{
                text = (has_fixed and "" or "✓ ") .. _("The folder I'm browsing (default)"),
                callback = function()
                    UIManager:close(dialog)
                    catalog:clearDownloadDir()
                    UIManager:show(InfoMessage:new{
                        text = _("Downloads now go into the folder you are browsing."),
                    })
                end,
                align = "left",
            }},
            {{
                text = (has_fixed and "✓ " or "") .. _("A fixed folder…")
                    .. (has_fixed and ("\n" .. fixed) or ""),
                callback = function()
                    UIManager:close(dialog)
                    self:chooseFixedDownloadDir()
                end,
                align = "left",
            }},
            {{
                text = _("Close"),
                callback = function()
                    UIManager:close(dialog)
                end,
            }},
        },
    }
    UIManager:show(dialog)
end

-- Fixed download directory chooser via KOReader's DownloadMgr
function MokuroCatalogViewer:chooseFixedDownloadDir()
    local catalog = self:getCatalog()
    local ok, DownloadMgr = pcall(require, "ui/downloadmgr")
    if ok and DownloadMgr then
        DownloadMgr:new{
            onConfirm = function(chosen_path)
                catalog:setDownloadDir(chosen_path)
                UIManager:show(InfoMessage:new{
                    text = string.format(_("Download folder set to:\n\n%s"), chosen_path),
                })
            end,
        }:chooseDir()
    else
        UIManager:show(InfoMessage:new{
            text = _("Download directory manager is not available."),
        })
    end
end

-- Title language preference dialog
function MokuroCatalogViewer:chooseTitleLang()
    local catalog = self:getCatalog()
    local dialog
    local langs = {
        { id = "native", text = _("Native (Japanese)") },
        { id = "english", text = _("English") },
        { id = "romaji", text = _("Romaji") },
        { id = "folder", text = _("Folder Name") },
    }

    local buttons = {}
    local current_lang = catalog:getTitleLang()
    for i, l in ipairs(langs) do
        local is_sel = (current_lang == l.id)
        table.insert(buttons, {{
            text = (is_sel and "● " or "○ ") .. l.text,
            bold = is_sel,
            callback = function()
                UIManager:close(dialog)
                catalog:setTitleLang(l.id)
                self:showSeriesMenu()
            end,
            align = "left",
        }})
    end

    dialog = ButtonDialog:new{
        title = _("Series Title Language"),
        buttons = buttons,
        shrink_unneeded_width = true,
    }
    UIManager:show(dialog)
end

-- Change server URL dialog
function MokuroCatalogViewer:changeServerUrl()
    local catalog = self:getCatalog()
    local dialog
    dialog = InputDialog:new{
        title = _("Mokuro Server URL"),
        input = catalog:getServerUrl(),
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = _("Default"),
                    callback = function()
                        UIManager:close(dialog)
                        catalog:setServerUrl(nil)
                        UIManager:show(InfoMessage:new{ text = _("Reset to default: https://mokuro.moe") })
                    end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local new_url = dialog:getInputText()
                        UIManager:close(dialog)
                        if new_url and new_url:gsub("%s+", "") ~= "" then
                            catalog:setServerUrl(new_url:match("^%s*(.-)%s*$"))
                            UIManager:show(InfoMessage:new{ text = _("Server URL saved:\n") .. new_url })
                        end
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

return MokuroCatalogViewer
