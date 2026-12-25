-- The reading panel: the few settings that matter most for PDFs, over the page
-- so every change shows at once. Books with flowing text get a shorter version.

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Event = require("ui/event")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Notification = require("ui/widget/notification")
local UI = require("sh_ui")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Screen = Device.screen
local px = UI.px

-- What "Use for every PDF" remembers.
local REMEMBERED = { "trim_page", "contrast", "white_threshold", "text_wrap", "font_size", "page_scroll",
    "zoom_mode_genus", "zoom_mode_type", "zoom_range_number", "zoom_direction",
    "zoom_overlap_h", "zoom_overlap_v" }
local TRIM_ON, TRIM_OFF = 1, 3

local Reading = InputContainer:extend{ ui = nil }

-- Fast starting values: a whole page per tap, like the Kindle's own reader, with
-- the blank margins trimmed and slightly darker text. Reflow and scan clean-up
-- look nice but take many times longer per page, so they stay off.
local PDF_START = { trim_page = TRIM_ON, zoom_mode_genus = 3, zoom_mode_type = 2, page_scroll = 0,
    contrast = 1.5, text_wrap = 0, white_threshold = 255 }

-- Extras that work in the background and are not part of this simple set-up.
-- They can be switched on again under Full KOReader menu > Plugin management.
local UNUSED = { "bookshortcuts", "calibre", "cloudstorage", "coverbrowser", "coverimage", "exporter",
    "httpinspector", "japanese", "kosync", "movetoarchive", "newsdownloader", "opds",
    "perceptionexpander", "qrclipboard", "readtimer", "statistics", "systemstat", "terminal",
    "texteditor", "vocabbuilder", "wallabag" }

function Reading.firstRun()
    local settings = G_reader_settings
    if settings:isTrue("simplehome_smooth") then return end
    settings:makeTrue("simplehome_smooth")
    for name, value in pairs(PDF_START) do settings:saveSetting("kopt_" .. name, value) end
    local off = settings:readSetting("plugins_disabled") or {}
    for _, name in ipairs(UNUSED) do off[name] = true end
    settings:saveSetting("plugins_disabled", off)
    -- Fewer black flashes: none for taps, and one clean-up every 12 pages.
    settings:makeFalse("flash_ui")
    settings:makeFalse("flash_keyboard")
    settings:saveSetting("full_refresh_count", 12)
end

function Reading:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        TapAnywhere = { GestureRange:new{ ges = "tap", range = self.dimen } },
        SwipeAnywhere = { GestureRange:new{ ges = "swipe", range = self.dimen } },
    }
    self:build()
end

function Reading:config() return self.ui.document.configurable end

function Reading:set(name, value) self.ui:handleEvent(Event:new("ConfigChange", name, value)) end
function Reading:send(...) self.ui:handleEvent(Event:new(...)) end

function Reading:layout()
    local config = self:config()
    if config.text_wrap == 1 then return "reflow" end
    local mode = self.ui.view.zoom_mode or ""
    if mode == "columns" then return "columns" end
    return mode:find("width") and "width" or "page"
end

function Reading:trimmed() return self:config().trim_page ~= TRIM_OFF end

function Reading:setLayout(layout)
    local config = self:config()
    local wrap = layout == "reflow" and 1 or 0
    if config.text_wrap ~= wrap then
        self:set("text_wrap", wrap)
        self:send("ReflowUpdated")
    end
    if layout == "width" or layout == "page" then
        local kind = self:trimmed() and "content" or "page"
        self:send("SetZoomMode", layout == "width" and kind .. "width" or kind)
    elseif layout == "columns" then
        self:set("page_scroll", 0)
        self:set("zoom_range_number", 2)
        self:set("zoom_direction", 6)  -- down the left column, then the right one
        self:set("zoom_overlap_h", 4)
        self:set("zoom_overlap_v", 12)
        self:set("zoom_mode_genus", 2)
        self:send("DefineZoom", 2)
    end
    self:send("RedrawCurrentPage")
end

function Reading:setTrim(on)
    local layout = self:layout()
    self:set("trim_page", on and TRIM_ON or TRIM_OFF)
    if layout == "width" or layout == "page" then self:setLayout(layout) end
    self:send("RedrawCurrentPage")
end

function Reading:setScroll(on)
    self:set("page_scroll", on and 1 or 0)
    self:send("SetScrollMode", on)
end

function Reading:resize(step)
    local size = math.max(0.3, math.min(2, self:config().font_size + step))
    self:set("font_size", size)
    self:send("FontSizeUpdate", size)
    self:send("RedrawCurrentPage")
end

function Reading:remember()
    local config = self:config()
    for _, name in ipairs(REMEMBERED) do
        if config[name] ~= nil then G_reader_settings:saveSetting("kopt_" .. name, config[name]) end
    end
    UIManager:show(Notification:new{ text = "New PDFs will open like this" })
end

-- One labelled line of choices. choices: { text, active, action }
function Reading:choices(label, width, choices)
    local label_width, height, gap = px(74), px(38), px(6)
    local each = math.floor((width - label_width - gap * (#choices - 1)) / #choices)
    local group = HorizontalGroup:new{ align = "center",
        LeftContainer:new{ dimen = Geom:new{ w = label_width, h = height },
            UI.text(label, 14, { color = UI.GRAY, width = label_width - px(4) }) } }
    for i, choice in ipairs(choices) do
        local text, on, action = choice[1], choice[2], choice[3]
        table.insert(group, UI.Tap:new{
            callback = function()
                action()
                self:refresh()
            end,
            FrameContainer:new{
                background = on and Blitbuffer.COLOR_BLACK or Blitbuffer.COLOR_WHITE,
                color = on and Blitbuffer.COLOR_BLACK or UI.GRAY,
                bordersize = px(1), radius = px(8), padding = 0,
                CenterContainer:new{ dimen = Geom:new{ w = each - 2 * px(1), h = height - 2 * px(1) },
                    UI.text(text, 15, { width = each - px(8),
                        color = on and Blitbuffer.COLOR_WHITE or Blitbuffer.COLOR_BLACK }) },
            },
        })
        if i < #choices then table.insert(group, HorizontalSpan:new{ width = gap }) end
    end
    return group
end

function Reading:tools(width)
    local tools = {
        { "menu", "Contents", function() self:send("ShowToc") end },
        { "next", "Go to page", function() self:send("ShowGotoDialog") end },
        { "search", "Search", function() self:send("ShowFulltextSearchInput") end },
        { "bookmark", "Bookmark", function()
            self:send("ToggleBookmark")
        end },
        { "library", "Bookmarks", function() self:send("ShowBookmark") end },
    }
    local group = HorizontalGroup:new{ align = "center" }
    local each = math.floor(width / #tools)
    for _, tool in ipairs(tools) do
        table.insert(group, UI.Tap:new{
            callback = function()
                UIManager:close(self)
                tool[3]()
            end,
            CenterContainer:new{ dimen = Geom:new{ w = each, h = px(54) },
                VerticalGroup:new{ align = "center", UI.icon(tool[1], 22),
                    VerticalSpan:new{ width = px(3) }, UI.text(tool[2], 12, { width = each - px(4) }) } },
        })
    end
    return group
end

function Reading:pdfRows(width)
    local config, layout = self:config(), self:layout()
    local rows = {
        self:choices("Page", width, {
            { "Whole", layout == "page", function() self:setLayout("page") end },
            { "Width", layout == "width", function() self:setLayout("width") end },
            { "2 columns", layout == "columns", function() self:setLayout("columns") end },
            { "Reflow (slow)", layout == "reflow", function() self:setLayout("reflow") end },
        }),
    }
    if layout == "reflow" then
        table.insert(rows, self:choices("Text size", width, {
            { "Smaller", false, function() self:resize(-0.1) end },
            { "Larger", false, function() self:resize(0.1) end },
        }))
    else
        table.insert(rows, self:choices("Margins", width, {
            { "Trim", self:trimmed(), function() self:setTrim(true) end },
            { "Keep", not self:trimmed(), function() self:setTrim(false) end },
        }))
        if layout == "width" then
            table.insert(rows, self:choices("Turning", width, {
                { "By screen", not self.ui.view.page_scroll, function() self:setScroll(false) end },
                { "Continuous", self.ui.view.page_scroll, function() self:setScroll(true) end },
            }))
        end
    end
    local contrast = {}
    for _, level in ipairs({ { "Normal", 1 }, { "Dark", 1.5 }, { "Darker", 3 }, { "Darkest", 6 } }) do
        table.insert(contrast, { level[1], math.abs((config.contrast or 1) - level[2]) < 0.01, function()
            self:set("contrast", level[2])
            self:send("GammaUpdate", level[2], true)
            self:send("RedrawCurrentPage")
        end })
    end
    table.insert(rows, self:choices("Text", width, contrast))
    local clean = (config.white_threshold or 255) < 255
    table.insert(rows, self:choices("Paper", width, {
        { "As is", not clean, function()
            self:set("white_threshold", 255)
            self:send("RedrawCurrentPage")
        end },
        { "Clean up scans (slower)", clean, function()
            self:set("white_threshold", 192)
            self:send("RedrawCurrentPage")
        end },
    }))
    return rows
end

function Reading:textRows(width)
    return { self:choices("Text size", width, {
        { "Smaller", false, function() self:send("DecreaseFontSize", 1) end },
        { "Larger", false, function() self:send("IncreaseFontSize", 1) end },
    }) }
end

function Reading:build()
    local margin = px(16)
    local width = self.dimen.w - 2 * margin
    local pdf = self.ui.paging ~= nil
    local rows = VerticalGroup:new{ align = "left", UI.bar(width, px(40),
        UI.text("Reading", 19, { bold = true }),
        UI.Tap:new{ callback = function() UIManager:close(self) end,
            CenterContainer:new{ dimen = Geom:new{ w = px(44), h = px(40) }, UI.icon("close", 20) } }) }
    for _, row in ipairs(pdf and self:pdfRows(width) or self:textRows(width)) do
        table.insert(rows, row)
        table.insert(rows, VerticalSpan:new{ width = px(8) })
    end
    local turned = Screen:getWidth() > Screen:getHeight()
    table.insert(rows, self:choices("Screen", width, {
        { "Upright", not turned, function() self:turn(Screen.DEVICE_ROTATED_UPRIGHT) end },
        { "Sideways", turned, function() self:turn(Screen.DEVICE_ROTATED_CLOCKWISE) end },
        { "Night", G_reader_settings:isTrue("night_mode"), function()
            UIManager:broadcastEvent(Event:new("ToggleNightMode"))
        end },
    }))
    table.insert(rows, VerticalSpan:new{ width = px(8) })
    table.insert(rows, UI.rule(width))
    table.insert(rows, self:tools(width))
    if pdf then
        table.insert(rows, UI.rule(width))
        table.insert(rows, UI.row{ width = width, height = px(44), title = "Use this for every new PDF",
            title_size = 16, plain = true, callback = function() self:remember() end })
    end
    if self[1] then self[1]:free() end
    local panel = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE, bordersize = 0, padding = 0,
        padding_left = margin, padding_right = margin, padding_bottom = px(6),
        width = self.dimen.w, rows,
    }
    self.panel_height = panel:getSize().h + px(2)
    self.panel_dimen = Geom:new{ x = 0, y = self.dimen.h - self.panel_height, w = self.dimen.w,
        h = self.panel_height }
    self[1] = VerticalGroup:new{ align = "left",
        VerticalSpan:new{ width = self.panel_dimen.y },
        UI.rule(self.dimen.w, Blitbuffer.COLOR_BLACK), UI.rule(self.dimen.w, Blitbuffer.COLOR_BLACK),
        panel }
end

function Reading:turn(mode)
    if Screen:getRotationMode() == mode then return end
    local ui = self.ui
    UIManager:close(self)
    self.gone = true
    ui:handleEvent(Event:new("SetRotationMode", mode))
    UIManager:nextTick(function() Reading.show(ui) end)
end

function Reading:refresh()
    if self.gone then return end
    self:build()
    UIManager:setDirty("all", "flashui")
end

function Reading:onTapAnywhere(_, ges)
    if ges.pos:notIntersectWith(self.panel_dimen) then UIManager:close(self) end
    return true
end

function Reading:onSwipeAnywhere(_, ges)
    if ges.direction == "south" then UIManager:close(self) end
    return true
end

function Reading:onShow() UIManager:setDirty(self, "flashui", self.panel_dimen) end
function Reading:onClose() UIManager:close(self) return true end
function Reading:onCloseWidget() UIManager:setDirty(nil, "flashui", self.dimen) end

function Reading.show(ui) UIManager:show(Reading:new{ ui = ui }) end

return Reading
