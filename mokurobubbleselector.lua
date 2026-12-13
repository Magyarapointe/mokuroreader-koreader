--[[
    MokuroBubbleSelector - key-driven speech bubble selection for non-touch devices.

    Draws an outline around one OCR bubble on the current page. Keys:
      Up/Down               move to the nearest bubble above / below
      Left/Right            move along the row; past the end, wrap to the next / previous row
      Page keys             previous / next page
      Press                 open the OCR text popup for the selected bubble
      Menu                  open the reader menu
      Back                  leave bubble selection
]]--

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InputContainer = require("ui/widget/container/inputcontainer")
local UIManager = require("ui/uimanager")

local Input = Device.input
local Screen = Device.screen

local MokuroBubbleSelector = InputContainer:extend{
    name = "MokuroBubbleSelector",
    plugin = nil,      -- the MokuroReader instance
    page_no = nil,
    page_data = nil,
    blocks = nil,
    index = 1,
}

function MokuroBubbleSelector:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }

    self.key_events = self.key_events or {}
    self.key_events.MokuroBubbleLeft  = { { "Left" },  event = "MokuroBubbleMove", args = { -1, 0 } }
    self.key_events.MokuroBubbleRight = { { "Right" }, event = "MokuroBubbleMove", args = { 1, 0 } }
    self.key_events.MokuroBubbleUp    = { { "Up" },    event = "MokuroBubbleMove", args = { 0, -1 } }
    self.key_events.MokuroBubbleDown  = { { "Down" },  event = "MokuroBubbleMove", args = { 0, 1 } }
    self.key_events.MokuroBubblePageFwd  = { { Input.group.PgFwd },  event = "MokuroBubblePage", args = 1 }
    self.key_events.MokuroBubblePageBack = { { Input.group.PgBack }, event = "MokuroBubblePage", args = -1 }
    self.key_events.MokuroBubbleOpen  = { { "Press" } }
    self.key_events.MokuroBubbleMenu  = { { "Menu" } }
    self.key_events.MokuroBubbleClose = { { Input.group.Back } }

    self:loadPage()
end

function MokuroBubbleSelector:loadPage()
    self.page_no = self.plugin.ui:getCurrentPage()
    self.page_data = self.plugin.parser:getPageData(self.plugin.mokuro_data, self.page_no)
    self.blocks = (self.page_data and self.page_data.blocks) or {}
    self.index = 1
    self.rows = nil
end

-- Group bubbles into rows (bubbles whose vertical extents overlap), each row sorted left to right.
function MokuroBubbleSelector:getRows()
    if self.rows then return self.rows end
    local items = {}
    for i, block in ipairs(self.blocks) do
        local box = block.box
        if box and #box >= 4 then
            table.insert(items, { index = i, x = (box[1] + box[3]) / 2, top = box[2], bottom = box[4] })
        end
    end
    table.sort(items, function(a, b) return a.top < b.top end)

    local rows = {}
    for _, item in ipairs(items) do
        local row = rows[#rows]
        if row then
            local overlap = math.min(row.bottom, item.bottom) - math.max(row.top, item.top)
            local smaller = math.min(row.bottom - row.top, item.bottom - item.top)
            if overlap > 0.25 * smaller then
                table.insert(row.items, item)
                row.top = math.min(row.top, item.top)
                row.bottom = math.max(row.bottom, item.bottom)
                item = nil
            end
        end
        if item then
            table.insert(rows, { top = item.top, bottom = item.bottom, items = { item } })
        end
    end
    for _, row in ipairs(rows) do
        table.sort(row.items, function(a, b) return a.x < b.x end)
    end
    self.rows = rows
    return rows
end

-- Step along the row; past either end, continue in the next row down (Left) or up (Right)
-- and wrap around the page.
function MokuroBubbleSelector:stepHorizontal(dx)
    local rows = self:getRows()
    local r, p
    for ri, row in ipairs(rows) do
        for pi, item in ipairs(row.items) do
            if item.index == self.index then r, p = ri, pi end
        end
    end
    if not r then return nil end

    if dx < 0 then
        if p > 1 then
            return rows[r].items[p - 1].index
        end
        local next_row = rows[r + 1] or rows[1]
        return next_row.items[#next_row.items].index
    else
        if p < #rows[r].items then
            return rows[r].items[p + 1].index
        end
        local prev_row = rows[r - 1] or rows[#rows]
        return prev_row.items[1].index
    end
end

-- Screen rectangle of the selected bubble, or nil if it is not visible.
function MokuroBubbleSelector:getRect()
    local block = self.blocks and self.blocks[self.index]
    if not block then return nil end
    local r = self.plugin:getBlockScreenRect(self.page_data, block, self.page_no)
    if not r then return nil end
    -- Pad the outline outwards so it doesn't sit on top of the text in the bubble
    local pad = Screen:scaleBySize(6)
    return Geom:new{
        x = math.floor(r.x) - pad,
        y = math.floor(r.y) - pad,
        w = math.ceil(r.w) + 2 * pad,
        h = math.ceil(r.h) + 2 * pad,
    }
end

function MokuroBubbleSelector:paintTo(bb, x, y)
    local rect = self:getRect()
    if not rect then return end
    -- Thin white outer line + black inner line so the outline shows on dark and light artwork
    bb:paintBorder(rect.x - 1, rect.y - 1, rect.w + 2, rect.h + 2, 1, Blitbuffer.COLOR_WHITE)
    bb:paintBorder(rect.x, rect.y, rect.w, rect.h, 2, Blitbuffer.COLOR_BLACK)
end

function MokuroBubbleSelector:refresh()
    UIManager:setDirty("all", "ui")
end

local function boxCenter(block)
    local box = block and block.box
    if not box or #box < 4 then return nil end
    return (box[1] + box[3]) / 2, (box[2] + box[4]) / 2
end

-- Nearest bubble in direction (dx, dy): must lie ahead of the current one, and
-- sideways offset counts double so the move follows the row/column you are in.
function MokuroBubbleSelector:findNeighbour(dx, dy)
    local cx, cy = boxCenter(self.blocks[self.index])
    if not cx then return nil end
    local best, best_score
    for i, block in ipairs(self.blocks) do
        local bx, by = boxCenter(block)
        if i ~= self.index and bx then
            local vx, vy = bx - cx, by - cy
            local along = vx * dx + vy * dy
            if along > 1 then
                local across = math.abs(vx * dy - vy * dx)
                local score = along + 2 * across
                if not best_score or score < best_score then
                    best, best_score = i, score
                end
            end
        end
    end
    return best
end

function MokuroBubbleSelector:onMokuroBubbleMove(args)
    local target
    if args[1] ~= 0 then
        target = self:stepHorizontal(args[1])
    else
        target = self:findNeighbour(args[1], args[2])
    end
    if target then
        self.index = target
        self:refresh()
    end
    return true
end

function MokuroBubbleSelector:onMokuroBubblePage(step)
    self.plugin.ui:handleEvent(Event:new("GotoViewRel", step))
    self:loadPage()
    self:refresh()
    return true
end

function MokuroBubbleSelector:onMokuroBubbleOpen()
    local block = self.blocks[self.index]
    if block then
        self.plugin:showMokuroPopup(block)
    end
    return true
end

-- The overlay is on top, so the reader's own Menu key handler never sees the key: pass it on
function MokuroBubbleSelector:onMokuroBubbleMenu()
    self.plugin.ui:handleEvent(Event:new("ShowMenu"))
    return true
end

function MokuroBubbleSelector:onMokuroBubbleClose()
    UIManager:close(self)
    return true
end

-- Called by KOReader's Home key handling to dismiss this window
function MokuroBubbleSelector:onClose()
    UIManager:close(self)
    return true
end

function MokuroBubbleSelector:onCloseWidget()
    if self.plugin and self.plugin.bubble_selector == self then
        self.plugin.bubble_selector = nil
    end
end

return MokuroBubbleSelector
