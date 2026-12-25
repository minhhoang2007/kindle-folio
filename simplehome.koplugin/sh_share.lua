-- Swaps books with the Mac app over the local network. Runs inside KOReader,
-- turns Wi-Fi on when it starts and off again when it stops.
--
-- The Mac connects and sends JSON lines, each optionally followed by file bytes.
-- A new Mac has to be allowed on the Kindle once. After that both sides hold a
-- shared key, and the Mac proves it knows the key without sending it.

local Books = require("sh_books")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local NetworkMgr = require("ui/network/manager")
local Notification = require("ui/widget/notification")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local rapidjson = require("rapidjson")
local sha2 = require("ffi/sha2")
local socket = require("socket")
local time = require("ui/time")
local util = require("util")

local PORT = 8377
local CHUNK = 65536
local BURST = time.ms(120)          -- how long to work before letting the screen react
local IDLE_LIMIT = time.s(20 * 60)  -- stop by itself after this long without a Mac,
                                    -- unless it is meant to be always ready
local STALL_LIMIT = time.s(30)
local TYPES = {}
for ext in ("pdf epub mobi azw azw3 fb2 djvu djv cbz cbr txt md html htm rtf docx chm zip"):gmatch("%w+") do
    TYPES[ext] = true
end

local Share = { on = false, state = "off", received = 0, listener = nil }

local function now() return time.monotonic() end

local function randomHex(bytes)
    local f = io.open("/dev/urandom", "rb")
    local raw = f:read(bytes)
    f:close()
    return (raw:gsub(".", function(c) return string.format("%02x", c:byte()) end))
end

local function macs() return G_reader_settings:readSetting("simplehome_macs") or {} end

local function kindleId()
    local id = G_reader_settings:readSetting("simplehome_id")
    if not id then
        id = randomHex(8)
        G_reader_settings:saveSetting("simplehome_id", id)
    end
    return id
end

local function tell(changes)
    for key, value in pairs(changes) do Share[key] = value or nil end
    if Share.listener then Share.listener() end
end

-- Leave the Kindle's own sleep timer out of it during a transfer.
local awake = false
local function keepAwake(on)
    if on ~= awake and Device:isKindle() then
        os.execute("lipc-set-prop -i com.lab126.powerd preventScreenSaver " .. (on and 1 or 0))
    end
    awake = on
end

local function firewall(action)
    if not Device:isKindle() then return end
    os.execute(string.format("iptables %s INPUT -p tcp --dport %d -j ACCEPT 2>/dev/null", action, PORT))
    os.execute(string.format("iptables %s OUTPUT -p tcp --sport %d -j ACCEPT 2>/dev/null", action, PORT))
end

-- One connected Mac ----------------------------------------------------------

local Client = {}
Client.__index = Client

function Client.new(sock)
    sock:settimeout(0)
    sock:setoption("tcp-nodelay", true)
    local self = setmetatable({ sock = sock, input = "", output = {}, nonce = randomHex(16),
        seen = now() }, Client)
    self:reply{ device = "kindle-drop", version = 2, id = kindleId(), nonce = self.nonce }
    return self
end

function Client:reply(fields) table.insert(self.output, rapidjson.encode(fields) .. "\n") end
function Client:refuse(message) self:reply{ ok = false, error = message } end

function Client:close()
    if self.incoming then
        self.incoming.file:close()
        os.remove(self.incoming.part)
    end
    if self.outgoing then self.outgoing.file:close() end
    if self.question then UIManager:close(self.question) end
    self.sock:close()
    self.dead = true
end

-- Sends what it can. Returns true if anything moved.
function Client:flush()
    local moved = false
    while true do
        local data = self.output[1]
        if not data then
            local out = self.outgoing
            data = out and out.file:read(CHUNK)
            if not data then
                if out then
                    out.file:close()
                    self.outgoing = nil
                    keepAwake(false)
                    tell{ state = "connected", file = false }
                end
                return moved
            end
            out.done = out.done + #data
            tell{ state = "sending", file = out.name, done = out.done, size = out.size }
            self.output[1] = data
        end
        local sent, problem, partial = self.sock:send(data)
        local count = sent or partial or 0
        if count > 0 then moved = true end
        if count == #data then
            table.remove(self.output, 1)
        else
            self.output[1] = data:sub(count + 1)
            if problem == "closed" then self.dead = true end
            return moved
        end
        if self.outgoing then return true end
    end
end

function Client:finishIncoming()
    local job = self.incoming
    self.incoming = nil
    job.file:close()
    keepAwake(false)
    if job.md5() ~= job.want then
        os.remove(job.part)
        tell{ state = "connected", file = false }
        return self:refuse("The file arrived damaged, please send it again")
    end
    local path = Books.freePath(job.name)
    if not os.rename(job.part, path) then
        os.remove(job.part)
        tell{ state = "connected", file = false }
        return self:refuse("Could not save the book")
    end
    local seconds = math.max(time.to_s(now() - job.started), 0.01)
    self:reply{ ok = true, saved = path:match("[^/]+$"), seconds = seconds }
    tell{ state = "connected", file = false, last = path,
        speed = job.size > 5e5 and job.size / seconds,
        received = Share.received + 1 }
    if not Share.listener then
        UIManager:show(Notification:new{ text = "Received " .. Books.title(path) })
    end
end

function Client:take(data)
    local job = self.incoming
    if not job then
        self.input = self.input .. data
        return self:readLines()
    end
    local extra
    if #data > job.size - job.done then
        extra = data:sub(job.size - job.done + 1)
        data = data:sub(1, job.size - job.done)
    end
    if not job.file:write(data) then
        job.file:close()
        os.remove(job.part)
        self.incoming = nil
        self.dead = true
        return tell{ state = "connected", file = false }
    end
    job.md5(data)
    job.done = job.done + #data
    if job.done >= job.size then
        self:finishIncoming()
        if extra then self:take(extra) end
    elseif now() - (job.shown or 0) > time.s(1) then
        job.shown = now()
        tell{ state = "receiving", file = job.name, done = job.done, size = job.size }
    end
end

function Client:readLines()
    while not self.incoming do
        local line, rest = self.input:match("^([^\n]*)\n(.*)$")
        if not line then
            if #self.input > 8192 then self.dead = true end
            return
        end
        self.input = rest
        local ok, request = pcall(rapidjson.decode, line)
        local op = ok and type(request) == "table" and request.op
        local handler = op and self["do_" .. tostring(op)]
        if not handler then
            self:refuse("Unknown request")
        elseif not self.trusted and op ~= "hello" then
            self:refuse("Not allowed yet")
        else
            local worked, problem = pcall(handler, self, request)
            if not worked then
                require("logger").warn("Simple Home share:", problem)
                self:refuse("Something went wrong on the Kindle")
            end
        end
        if self.incoming and self.input ~= "" then
            local early = self.input
            self.input = ""
            self:take(early)
        end
    end
end

function Client:welcome(key)
    self.trusted = true
    self:reply{ ok = true, key = key }
    tell{ state = "connected" }
end

function Client:do_hello(request)
    local id, name = tostring(request.id), tostring(request.name or "Mac"):sub(1, 60)
    local known = macs()[id]
    if known and request.proof == sha2.sha256(known.key .. self.nonce) then return self:welcome() end
    if self.question then return end
    self.question = ConfirmBox:new{
        text = "Allow this Mac to send and receive books?\n\n" .. name,
        ok_text = "Allow",
        cancel_text = "No",
        ok_callback = function()
            self.question = nil
            if self.dead then return end
            local key, all = randomHex(32), macs()
            all[id] = { name = name, key = key }
            G_reader_settings:saveSetting("simplehome_macs", all)
            G_reader_settings:flush()
            self:welcome(key)
        end,
        cancel_callback = function()
            self.question = nil
            self:refuse("The Kindle said no")
        end,
    }
    UIManager:show(self.question)
end

function Client:do_list()
    local folder, books = Books.folder(), rapidjson.array({})
    for _, book in ipairs(Books.list()) do
        table.insert(books, { name = book.file:sub(#folder + 2), size = book.size })
    end
    self:reply{ ok = true, books = books }
end

function Client:do_put(request)
    local name = tostring(request.name):match("([^/\\]+)$") or ""
    local size = tonumber(request.size) or 0
    local ext = name:match("[^%.]%.(%w+)$")
    if not ext or not TYPES[ext:lower()] then return self:refuse("That file type is not supported") end
    if size <= 0 or size ~= math.floor(size) then return self:refuse("The file is empty") end
    local free = util.diskUsage(Books.folder()).available
    if free and size + 20e6 > free then return self:refuse("Not enough space on the Kindle") end
    local part = string.format("%s/.incoming-%s.part", Books.folder(), randomHex(4))
    local file = io.open(part, "wb")
    if not file then return self:refuse("Could not save the book") end
    file:setvbuf("full", 262144)
    self.incoming = { file = file, part = part, name = name, size = size, done = 0,
        want = request.md5, md5 = sha2.md5(), started = now() }
    keepAwake(true)
    tell{ state = "receiving", file = name, done = 0, size = size }
    self:reply{ ok = true }
end

function Client:do_get(request)
    local name = tostring(request.name)
    local path = Books.folder() .. "/" .. name
    if name:sub(1, 1) == "/" or ("/" .. name .. "/"):find("/../", 1, true)
            or lfs.attributes(path, "mode") ~= "file" then
        return self:refuse("No such book")
    end
    local file, md5 = io.open(path, "rb"), sha2.md5()
    for data in function() return file:read(CHUNK) end do md5(data) end
    file:seek("set", 0)
    local size = lfs.attributes(path, "size")
    self:reply{ ok = true, size = size, md5 = md5() }
    self.outgoing = { file = file, name = name:match("[^/]+$"), size = size, done = 0 }
    keepAwake(true)
end

-- Reads and writes once. Returns true if anything moved.
function Client:step()
    local moved = self:flush()
    if self.dead then return moved end
    local data, problem, partial = self.sock:receive(CHUNK)
    data = data or partial
    if data and #data > 0 then
        moved = true
        self:take(data)
    end
    if problem == "closed" then self.dead = true end
    if moved then
        self.seen = now()
    elseif (self.incoming or self.outgoing) and now() - self.seen > STALL_LIMIT then
        self.dead = true
    end
    return moved
end

-- The service ----------------------------------------------------------------

function Share.isOn() return Share.on end
function Share.isPaired() return next(macs()) ~= nil end

local function listen()
    if not Share.on then return end
    local server, problem = socket.bind("*", PORT, 4)
    Share.wait = nil
    if not server then return Share.stop("Could not start: " .. tostring(problem)) end
    server:settimeout(0)
    Share.server = server
    firewall("-I")
    local probe = socket.udp()
    probe:setpeername("192.0.2.1", 9)
    local address = probe:getsockname()
    probe:close()
    local network = NetworkMgr.getCurrentNetwork and NetworkMgr:getCurrentNetwork()
    Share.active = now()
    tell{ state = "ready", address = address, network = network and network.ssid or false }
    UIManager:scheduleIn(0.1, Share.work)
end

function Share.work()
    if not Share.on or not Share.server then return end
    local incoming = Share.server:accept()
    if incoming then
        local current = Share.client
        if current and (current.incoming or current.outgoing) and now() - current.seen < time.s(3) then
            incoming:close()
        else
            if Share.client then Share.client:close() end
            Share.client = Client.new(incoming)
        end
    end
    local client, moved = Share.client, false
    if client then
        Share.active = now()
        local started = now()
        repeat
            local progress = client:step()
            moved = moved or progress
        until not progress or client.dead or now() - started > BURST
        if client.dead then
            client:close()
            Share.client = nil
            keepAwake(false)
            tell{ state = "ready", file = false }
        end
    elseif not Share.always() and now() - Share.active > IDLE_LIMIT then
        return Share.stop("Turned off to save battery")
    end
    local busy = client and (client.incoming or client.outgoing)
    UIManager:scheduleIn(moved and 0.001 or busy and 0.01 or client and 0.1 or 0.4, Share.work)
end

function Share.always() return G_reader_settings:nilOrTrue("simplehome_always") end

-- Called at start-up and every time the Kindle wakes. Works in the background:
-- no messages, and no fuss when there is no known network around.
function Share.startQuietly()
    if Share.on or Share.paused or not Share.always() then return end
    Share.on = true
    tell{ state = "wifi", problem = false, received = 0, last = false, address = false }
    if NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then return listen() end
    if not NetworkMgr:isWifiOn() then
        Share.wifi_by_us = true
        if Device:isKindle() then
            NetworkMgr:restoreWifiAsync()  -- the quiet one, without a network list
        else
            NetworkMgr:turnOnWifi()
        end
    end
    local tries = 0
    Share.wait = function()
        tries = tries + 1
        if NetworkMgr:isConnected() then return listen() end
        if tries >= 40 then return Share.stop() end
        UIManager:scheduleIn(1, Share.wait)
    end
    UIManager:scheduleIn(1, Share.wait)
end

function Share.start()
    Share.paused = nil
    if Share.on then
        if Share.server or not Share.wait then return end
        Share.stop()  -- was still trying quietly, now the user is watching
    end
    Share.on = true
    Share.standby_held = true
    UIManager:preventStandby()
    tell{ state = "wifi", problem = false, received = 0, last = false, address = false }
    if NetworkMgr:isWifiOn() and NetworkMgr:isConnected() then return listen() end
    Share.wifi_by_us = not NetworkMgr:isWifiOn()
    NetworkMgr:turnOnWifiAndWaitForConnection(listen)
    -- The callback never comes if there is no known network in reach.
    UIManager:scheduleIn(50, Share.noNetwork)
end

function Share.noNetwork()
    if Share.on and not Share.server then
        Share.stop("No Wi-Fi network. Pick one in Settings, or use your phone's hotspot.")
    end
end

function Share.stop(problem)
    if not Share.on then return end
    UIManager:unschedule(Share.work)
    UIManager:unschedule(Share.noNetwork)
    if Share.wait then UIManager:unschedule(Share.wait) end
    Share.wait = nil
    Share.on = false
    if Share.client then Share.client:close() end
    if Share.server then
        Share.server:close()
        firewall("-D")
    end
    Share.client, Share.server = nil, nil
    keepAwake(false)
    if Share.standby_held then UIManager:allowStandby() end
    Share.standby_held = nil
    if Share.wifi_by_us then
        Share.wifi_by_us = nil
        NetworkMgr:turnOffWifi()
    end
    tell{ state = "off", problem = problem or false, file = false }
end

-- The user switched it off, so leave it off until they ask for it again.
function Share.pause()
    Share.stop()
    Share.paused = true
end

function Share.forget()
    Share.stop()
    G_reader_settings:delSetting("simplehome_macs")
end

return Share
