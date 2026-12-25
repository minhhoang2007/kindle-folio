local BD = require("ui/bidi")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local DocSettings = require("docsettings")
local DocumentRegistry = require("document/documentregistry")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local md5 = require("ffi/sha2").md5
local util = require("util")

local Books = {}

-- Where books live. The Mac app uses the same folder.
function Books.folder()
    local dir = G_reader_settings:readSetting("home_dir")
    if not dir or lfs.attributes(dir, "mode") ~= "directory" then
        dir = lfs.attributes("/mnt/us/documents", "mode") and "/mnt/us/documents/Books"
            or DataStorage:getFullDataDir() .. "/books"
        util.makePath(dir)
        G_reader_settings:saveSetting("home_dir", dir)
    end
    return dir
end

function Books.title(file)
    local _, name = util.splitFilePathName(file)
    return (util.splitFileNameSuffix(name):gsub("_", " "))
end

-- A path in the books folder that is not taken yet.
function Books.freePath(name)
    name = util.getSafeFilename(name)
    local stem, ext = util.splitFileNameSuffix(name)
    local path, n = Books.folder() .. "/" .. name, 2
    while lfs.attributes(path) do
        path = string.format("%s/%s (%d).%s", Books.folder(), stem, n, ext)
        n = n + 1
    end
    return path
end

local function scan(dir, found)
    for name in lfs.dir(dir) do
        if name:sub(1, 1) ~= "." and not name:match("%.sdr$") then
            local path = dir .. "/" .. name
            local attr = lfs.attributes(path)
            if attr and attr.mode == "directory" then
                scan(path, found)
            elseif attr and DocumentRegistry:hasProvider(path) then
                table.insert(found, { file = path, time = attr.modification, size = attr.size })
            end
        end
    end
    return found
end

function Books.list()
    local books = scan(Books.folder(), {})
    table.sort(books, function(a, b)
        if a.time ~= b.time then return a.time > b.time end
        return a.file < b.file
    end)
    return books
end

function Books.percent(file)
    if not DocSettings:hasSidecarFile(file) then return end
    return DocSettings:open(file):readSetting("percent_finished")
end

-- A small cover picture, made once per book and kept in the cache.
function Books.cover(file)
    local attr = lfs.attributes(file)
    if not attr then return end
    local dir = DataStorage:getDataDir() .. "/cache/simplehome"
    local path = string.format("%s/%s.png", dir, md5(file .. attr.size .. attr.modification))
    if lfs.attributes(path, "size") then
        return lfs.attributes(path, "size") > 0 and path or nil
    end
    util.makePath(dir)
    local ok, bb = pcall(function()
        return require("apps/filemanager/filemanagerbookinfo"):getCoverImage(nil, file)
    end)
    if ok and bb then
        local scale = math.min(1, 400 / bb:getHeight())
        local small = bb:scale(math.floor(bb:getWidth() * scale), math.floor(bb:getHeight() * scale))
        small:writePNG(path)
        small:free()
        bb:free()
        return path
    end
    -- An empty file means "no cover", so we do not try again every time.
    local f = io.open(path, "w")
    if f then f:close() end
end

function Books.show(opts)
    local UI = require("sh_ui")
    local list
    local items = {}
    for _, book in ipairs(Books.list()) do
        local file = book.file
        local percent = Books.percent(file)
        local _, ext = util.splitFileNameSuffix(file)
        table.insert(items, {
            title = BD.auto(Books.title(file)),
            subtitle = string.format("%s, %s", ext:upper(), util.getFriendlySize(book.size)),
            icon = ext:lower() == "pdf" and "paper" or "book",
            right = percent and string.format("%d%%", math.floor(percent * 100 + 0.5)) or "New",
            plain = true,
            callback = function()
                UIManager:close(list)
                opts.on_open(file)
            end,
            hold_callback = function()
                UIManager:show(ConfirmBox:new{
                    text = "Delete this book?\n\n" .. Books.title(file),
                    ok_text = "Delete",
                    ok_callback = function()
                        os.remove(file)
                        DocSettings:open(file):purge()
                        UIManager:close(list)
                        if opts.on_change then opts.on_change() end
                        Books.show(opts)
                    end,
                })
            end,
        })
    end
    list = UI.List:new{
        title = "Library", items = items,
        empty = "No books yet. Get some with Web or Transfer.",
        headerRight = function() return UI.text("Hold a book to delete it", 13, { color = UI.GRAY }) end,
    }
    UIManager:show(list)
end

return Books
