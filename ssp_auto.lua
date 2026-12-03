-- ============================================================================
--  GrowLauncher Auto SSP: Tap-Tap SSP, Range Drop 200, & Auto Restock Vend
--  Semua konstanta delay & aturan berada di paling atas agar mudah dicustom.
-- ============================================================================

-- ============================================================================
-- 1. KONSTANTA & DELAY DEFAULT (ATUR CUSTOM DI SINI)
-- ============================================================================
local CONST = {
  -- Item & Kapasitas
  SSP_ITEM_ID                  = 5706, -- Item ID Small Seed Pack
  DROP_STACK_TARGET            = 200,  -- Drop seed saat jumlah di backpack mencapai angka ini
  TILE_DROP_MAX_AMOUNT         = 4000, -- Batas kapasitas drop dalam 1 tile
  VEND_MAX_STOCK               = 5000, -- Kapasitas maksimal stok Vending Machine (5k)
  DROP_STANDING_OFFSET_X       = 0,    -- 0 = TP tepat ke koordinat terekam; -1/1 = berdiri di samping tile
  AUTO_VEND_AFTER_SSP_DONE     = true, -- Otomatis jalankan Auto Vend setelah semua SSP terbuka
  AUTO_VEND_ON_NEAR_FULL_INV   = true, -- Auto masukin seed ke vend jika jenis item backpack hampir penuh
  DROP_SEED_ON_VEND_FULL       = true, -- Drop seed ke tile vend-full jika vend yang cocok sudah penuh
  INV_NEAR_FULL_UNIQUE_ITEMS   = 16,   -- Batas jenis item unik pemicu Auto Vend tengah jalan
  WORLD_MAX_X                  = 99,   -- Batas X internal GrowLauncher (0-based)
  WORLD_MAX_Y                  = 59,   -- Batas Y internal GrowLauncher (0-based)

  -- Delay Per Aksi (dalam milidetik / ms) — dibedakan & jelas untuk tiap tahap (Preset Humanlike)
  DELAY_CONSUME_SSP_MS         = 500,  -- Delay antar tap/buka 1 pack SSP
  DELAY_AFTER_TP_DROP_MS       = 550,  -- Delay setelah TP ke tile drop sebelum kirim packet drop
  DELAY_DROP_CONFIRM_MS        = 750,  -- Jeda antara packet action|drop dan konfirmasi drop_item
  DELAY_AFTER_DROP_SEED_MS     = 3000, -- Delay setelah konfirmasi drop 200 seed
  DELAY_SWITCH_FULL_TILE_MS    = 800,  -- Delay sebelum TP pindah ke tile [i+1] saat tile penuh
  DELAY_AFTER_TP_VEND_MS       = 600,  -- Delay setelah TP ke tile vend sebelum wrench vend
  DELAY_VEND_WRENCH_MS         = 750,  -- Delay setelah wrench vend sebelum kirim vend_edit addstock
  DELAY_INSERT_SEED_VEND_MS    = 850,  -- Delay setelah kirim addstock masukin seed ke vend
  DELAY_CHECK_NEXT_SEED_MS     = 550,  -- Delay setelah proses 1 seed sebelum cek seed berikutnya di vend

  -- Rate Limiter Anti-Brutal Packet (mencegah spam packet / disconnect)
  MIN_PACKET_INTERVAL_MS       = 320,  -- Jarak minimum wajib antar packet keluar
  PACKET_JITTER_MAX_MS         = 220,  -- Tambahan jitter acak 0..N ms agar ritme tidak kaku
  BURST_PACKET_LIMIT           = 12,   -- Jumlah packet beruntun sebelum jeda istirahat
  DELAY_BURST_COOLDOWN_MS      = 2000, -- Jeda istirahat setelah mencapai BURST_PACKET_LIMIT
  DELAY_SERVER_WARN_BACKOFF_MS = 2500, -- Cooldown otomatis jika server memberi peringatan terlalu cepat

  -- Deteksi Lag / Disconnect
  LAG_STALL_TIMEOUT_MS         = 1500, -- Durasi SSP tidak berkurang yang dianggap lag
  DELAY_LAG_PAUSE_MS           = 4000, -- Jeda tanpa packet saat lag terdeteksi
  MAX_LAG_RETRIES              = 3,    -- Batas jeda lag beruntun sebelum stop aman
  DISCONNECT_TIMEOUT_MS        = 10000,-- Stop aman jika GetLocal() nil selama durasi ini
  MAX_TILE_DROP_FAILS          = 2,    -- Gagal drop N kali pada 1 tile -> anggap penuh & lanjut tile berikutnya
  DEBUG_LOG                    = true, -- Tampilkan log debug detail di Console GrowLauncher
}

local PATTERNS = {
  tileFull = { "find an emptier spot", "too many items" },
  vendFull = { "vending machine is full", "cannot hold any more", "too many items in this vending" },
  slowDown = { "too fast", "please wait", "slow down", "try again in" },
  disc     = { "disconnected?!", "connection lost" },
}

-- ============================================================================
-- 2. BINDING API GROWLAUNCHER
-- ============================================================================
local GL = {
  log           = log or LogToConsole or logToConsole,
  getLocal      = getLocal or GetLocal,
  getInventory  = getInventory or GetInventory,
  getObjectList = getObjectList or GetObjectList,
  getTile       = getTile or GetTile,
  getTiles      = getTiles or GetTiles,
  getItemInfo   = getItemInfoByID or GetItemInfoByID,
  getTime       = getTime or GetTime,
  findPath      = FindPath or findPath,
  sendPacket    = sendPacket or SendPacket,
  sendPacketRaw = sendPacketRaw or SendPacketRaw,
  sendVariant   = sendVariant or SendVariant,
  addHook       = addHook or AddHook,
  applyHook     = applyHook or ApplyHook,
  sleep         = sleep or Sleep,
  editValue     = editValue,
  editToggle    = editToggle,
  addCategory   = addCategory,
  addIntoModule = addIntoModule,
  runCoroutine  = runCoroutine,
}

local function clampInt(val, lo, hi, fallback)
  local n = tonumber(val)
  if not n then return fallback end
  n = math.floor(n)
  if n < lo then return lo end
  if n > hi then return hi end
  return n
end

local function logConsole(colorCode, tag, msg)
  if type(GL.log) == "function" then
    GL.log("`c[SSP Auto]" .. colorCode .. "[" .. tag .. "] `o" .. tostring(msg))
  end
end

local function logDebug(tag, msg)
  if CONST.DEBUG_LOG then logConsole("`7", tag, msg) end
end

local function logWarn(tag, msg)
  logConsole("`e", "WARN:" .. tag, msg)
end

local function logErr(tag, msg)
  logConsole("`4", "ERR:" .. tag, msg)
end

-- ============================================================================
-- 3. PENYIMPANAN PREFERENCES & STATE RUNTIME (TERBATAS / ANTI MEMORY LEAK)
-- ============================================================================
local ConfigStore = {}
do
  local okMod, prefsMod = pcall(require, "preferences")
  local store = nil
  if okMod and prefsMod then
    local okNew, inst = pcall(function() return prefsMod:new("ssp_auto_config.json") end)
    if okNew and inst then
      store = inst
    else
      logWarn("PREFS", "Gagal buat instance ssp_auto_config.json: " .. tostring(inst))
    end
  else
    logWarn("PREFS", "Modul preferences tidak tersedia: " .. tostring(prefsMod))
  end
  local dirty, lastFlushSec = false, 0

  function ConfigStore.get(key, defaultVal)
    if not store then return defaultVal end
    local ok, v = pcall(function() return store:get(key, defaultVal) end)
    if not ok then
      logWarn("PREFS", "Gagal baca key '" .. tostring(key) .. "': " .. tostring(v))
      return defaultVal
    end
    return (v ~= nil) and v or defaultVal
  end

  function ConfigStore.set(key, val)
    if store then
      local ok, err = pcall(function() store:set(key, val) end)
      if not ok then
        logWarn("PREFS", "Gagal set key '" .. tostring(key) .. "': " .. tostring(err))
      else
        dirty = true
      end
    end
  end

  function ConfigStore.flush(force)
    if not store or not dirty then return end
    local now = (os and os.time) and os.time() or 0
    if force or (now - lastFlushSec >= 1) then
      local ok, err = pcall(function() store:save() end)
      if not ok then
        logWarn("PREFS", "Gagal save ssp_auto_config.json: " .. tostring(err))
      else
        dirty = false
        lastFlushSec = now
      end
    end
  end
end

local State = {
  active          = false,
  workerBusy      = false,
  mode            = "ssp", -- "ssp" | "vend"
  stopReason      = nil,
  dropRange       = {},
  rangeIndex      = 1,
  vendDropRange   = {},
  vendDropIndex   = 1,
  fullVends       = {},
  blockedTiles    = {},
  lastVendDialog  = nil,
  flags           = { tileFull = false, vendFull = false, serverWarn = false },
  lastPacketMs    = 0,
  burstCount      = 0,
  fallbackClockMs = 0,
  nilDurationMs   = 0,
  packsOpened     = 0,

  cfg = {
    start_x           = clampInt(ConfigStore.get("start_x", 100), 1, 100, 100),
    start_y           = clampInt(ConfigStore.get("start_y", 50), 1, 60, 50),
    end_x             = clampInt(ConfigStore.get("end_x", 95), 1, 100, 95),
    end_y             = clampInt(ConfigStore.get("end_y", 50), 1, 60, 50),
    vend_drop_start_x = clampInt(ConfigStore.get("vend_drop_start_x", 100), 1, 100, 100),
    vend_drop_start_y = clampInt(ConfigStore.get("vend_drop_start_y", 51), 1, 60, 51),
    vend_drop_end_x   = clampInt(ConfigStore.get("vend_drop_end_x", 95), 1, 100, 95),
    vend_drop_end_y   = clampInt(ConfigStore.get("vend_drop_end_y", 51), 1, 60, 51),
    consume_ms     = clampInt(ConfigStore.get("consume_ms", CONST.DELAY_CONSUME_SSP_MS), 50, 30000, CONST.DELAY_CONSUME_SSP_MS),
    tp_drop_ms     = clampInt(ConfigStore.get("tp_drop_ms", CONST.DELAY_AFTER_TP_DROP_MS), 50, 30000, CONST.DELAY_AFTER_TP_DROP_MS),
    drop_ms        = clampInt(ConfigStore.get("drop_ms", CONST.DELAY_AFTER_DROP_SEED_MS), 100, 30000, CONST.DELAY_AFTER_DROP_SEED_MS),
    switch_tile_ms = clampInt(ConfigStore.get("switch_tile_ms", CONST.DELAY_SWITCH_FULL_TILE_MS), 50, 30000, CONST.DELAY_SWITCH_FULL_TILE_MS),
    tp_vend_ms     = clampInt(ConfigStore.get("tp_vend_ms", CONST.DELAY_AFTER_TP_VEND_MS), 50, 30000, CONST.DELAY_AFTER_TP_VEND_MS),
    insert_vend_ms = clampInt(ConfigStore.get("insert_vend_ms", CONST.DELAY_INSERT_SEED_VEND_MS), 50, 30000, CONST.DELAY_INSERT_SEED_VEND_MS),
    next_seed_ms   = clampInt(ConfigStore.get("next_seed_ms", CONST.DELAY_CHECK_NEXT_SEED_MS), 50, 30000, CONST.DELAY_CHECK_NEXT_SEED_MS),
  },
}

local function notify(msg)
  if type(GL.log) == "function" then GL.log("`c[SSP Auto] `o" .. tostring(msg)) end
  if type(GL.sendVariant) == "function" then
    pcall(GL.sendVariant, { v1 = "OnTextOverlay", v2 = tostring(msg) })
  end
end

local function halt(reason)
  if not State.stopReason then State.stopReason = reason end
  State.active = false
end

-- ============================================================================
-- 4. PACER (INTERRUPTIBLE SLEEP & ANTI-BRUTAL RATE LIMITER)
-- ============================================================================
local Pacer = {}

function Pacer.nowMs()
  if type(GL.getTime) == "function" then
    local ok, t = pcall(GL.getTime)
    if ok and tonumber(t) then return tonumber(t) end
  end
  return State.fallbackClockMs
end

function Pacer.sleepSlice(ms)
  local remaining = math.max(0, math.floor(tonumber(ms) or 0))
  while remaining > 0 and State.active do
    local chunk = math.min(remaining, 100)
    GL.sleep(chunk)
    State.fallbackClockMs = State.fallbackClockMs + chunk
    remaining = remaining - chunk

    if GL.getLocal() == nil then
      State.nilDurationMs = State.nilDurationMs + chunk
      if State.nilDurationMs >= CONST.DISCONNECT_TIMEOUT_MS then
        halt("Disconnect (karakter tidak ditemukan)")
      end
    else
      State.nilDurationMs = 0
    end
  end
end

function Pacer.waitSlot()
  if not State.active then return false end

  if State.flags.serverWarn then
    State.flags.serverWarn = false
    notify("`eServer sibuk, jeda " .. (CONST.DELAY_SERVER_WARN_BACKOFF_MS / 1000) .. "s")
    Pacer.sleepSlice(CONST.DELAY_SERVER_WARN_BACKOFF_MS)
    if not State.active then return false end
  end

  if State.burstCount >= CONST.BURST_PACKET_LIMIT then
    State.burstCount = 0
    Pacer.sleepSlice(CONST.DELAY_BURST_COOLDOWN_MS)
    if not State.active then return false end
  end

  local now = Pacer.nowMs()
  if State.lastPacketMs > 0 then
    local gap = now - State.lastPacketMs
    if gap >= 0 and gap < CONST.MIN_PACKET_INTERVAL_MS then
      Pacer.sleepSlice(CONST.MIN_PACKET_INTERVAL_MS - gap)
      if not State.active then return false end
    end
  end

  if CONST.PACKET_JITTER_MAX_MS > 0 then
    Pacer.sleepSlice(math.random(0, CONST.PACKET_JITTER_MAX_MS))
    if not State.active then return false end
  end

  State.lastPacketMs = Pacer.nowMs()
  State.burstCount = State.burstCount + 1
  return State.active
end

function Pacer.sendPacket(ptype, payload)
  if not Pacer.waitSlot() then return false end
  GL.sendPacket(ptype, payload)
  return true
end

function Pacer.sendPacketRaw(flag, pkt)
  if not Pacer.waitSlot() then return false end
  GL.sendPacketRaw(flag, pkt)
  return true
end

-- ============================================================================
-- 5. WORLD, KOORDINAT, TELEPORT, & VENDING SCANNER
-- ============================================================================
local World = {}

function World.playerTile()
  local me = GL.getLocal()
  if not me or not me.posX or not me.posY then return nil end
  return math.floor(tonumber(me.posX) / 32), math.floor(tonumber(me.posY) / 32)
end

function World.isAtTile(tx, ty)
  local mx, my = World.playerTile()
  return mx ~= nil and mx == tx and my == ty
end

function World.teleportTo(tx, ty)
  if not State.active then return false end
  if World.isAtTile(tx, ty) then return true end
  for attempt = 1, 2 do
    local ok, res = pcall(GL.findPath, tx, ty)
    if ok then
      for _ = 1, 25 do
        if World.isAtTile(tx, ty) then return true end
        Pacer.sleepSlice(100)
        if not State.active then return false end
      end
    else
      logErr("TP", "FindPath(" .. (tx + 1) .. "," .. (ty + 1) .. ") error: " .. tostring(res))
    end
    if attempt == 1 then Pacer.sleepSlice(600) end
  end
  if not World.isAtTile(tx, ty) then
    logWarn("TP", "Gagal TP ke tile (" .. (tx + 1) .. "," .. (ty + 1) .. ")")
    return false
  end
  return true
end

function World.isTileWalkable(tx, ty)
  if tx < 0 or tx > CONST.WORLD_MAX_X or ty < 0 or ty > CONST.WORLD_MAX_Y then return false end
  if type(GL.getTile) ~= "function" then return true end
  local ok, t = pcall(GL.getTile, tx, ty)
  if not ok or type(t) ~= "table" then return true end
  if t.collidable ~= nil then return not t.collidable end
  return (t.fg or 0) == 0
end

function World.dropLandingTile()
  local me = GL.getLocal()
  if not me or me.isLeft == nil or not me.posX or not me.posY then return nil end
  local sx = math.floor(tonumber(me.posX) / 32)
  local sy = math.floor(tonumber(me.posY) / 32)
  local isLeft = (me.isLeft == true or me.isLeft == 1)
  return isLeft and (sx - 1) or (sx + 1), sy
end

function World.getTileDroppedAmount(tx, ty)
  local ok, objs = pcall(GL.getObjectList)
  if not ok or type(objs) ~= "table" then
    if not ok then logErr("WORLD", "getObjectList error: " .. tostring(objs)) end
    return 0, false
  end
  local total = 0
  for _, o in pairs(objs) do
    local ox = o.posX or (o.pos and o.pos.x)
    local oy = o.posY or (o.pos and o.pos.y)
    if ox and oy then
      local gx = ox > 100 and math.floor(ox / 32) or math.floor(ox)
      local gy = oy > 60 and math.floor(oy / 32) or math.floor(oy)
      if gx == tx and gy == ty then
        total = total + (tonumber(o.amount) or 0)
      end
    end
  end
  return total, true
end

function World.canDropAtLanding(lx, ly, dropAmount)
  if not World.isTileWalkable(lx, ly) then return false end
  local amt, readable = World.getTileDroppedAmount(lx, ly)
  local needed = dropAmount or CONST.DROP_STACK_TARGET
  if readable and (amt + needed > CONST.TILE_DROP_MAX_AMOUNT) then
    return false
  end
  return true
end

function World.buildTileRange(sx, sy, ex, ey)
  sx = clampInt(sx, 0, CONST.WORLD_MAX_X, 0)
  sy = clampInt(sy, 0, CONST.WORLD_MAX_Y, 0)
  ex = clampInt(ex, 0, CONST.WORLD_MAX_X, sx)
  ey = clampInt(ey, 0, CONST.WORLD_MAX_Y, sy)

  local stepX = (ex >= sx) and 1 or -1
  local stepY = (ey >= sy) and 1 or -1
  local list = {}
  for y = sy, ey, stepY do
    for x = sx, ex, stepX do
      list[#list + 1] = { x = x, y = y }
    end
  end
  return list
end

function World.getVendVolume(vx, vy)
  if type(GL.getTile) == "function" then
    local ok, t = pcall(GL.getTile, vx, vy)
    if ok and type(t) == "table" and type(t.extra) == "table" then
      return tonumber(t.extra.volume)
    end
  end
  if type(GL.getTiles) == "function" then
    local ok, tiles = pcall(GL.getTiles)
    if ok and type(tiles) == "table" then
      for _, t in pairs(tiles) do
        if type(t) == "table" and t.x == vx and t.y == vy and type(t.extra) == "table" then
          return tonumber(t.extra.volume)
        end
      end
    end
  end
  return nil
end

function World.scanWorldVends()
  local byItem = {}
  if type(GL.getTiles) ~= "function" then
    logErr("VEND", "API getTiles tidak tersedia (type=" .. type(GL.getTiles) .. ")")
    return byItem
  end
  local ok, tiles = pcall(GL.getTiles)
  if not ok or type(tiles) ~= "table" then
    logErr("VEND", "getTiles gagal/bukan table: " .. tostring(tiles))
    return byItem
  end
  local kindCount = 0
  for _, t in pairs(tiles) do
    if type(t) == "table" and type(t.extra) == "table" then
      local vendItem = tonumber(t.extra.vend_item)
      if vendItem and vendItem > 0 and t.x ~= nil and t.y ~= nil then
        if not byItem[vendItem] then
          byItem[vendItem] = {}
          kindCount = kindCount + 1
        end
        local list = byItem[vendItem]
        list[#list + 1] = { x = tonumber(t.x), y = tonumber(t.y) }
      end
    end
  end
  logDebug("VEND", "Scan vend selesai: " .. kindCount .. " jenis item vend ditemukan")
  return byItem
end

-- ============================================================================
-- 6. INVENTORY & AKSI GAME (SSP, DROP, VEND)
-- ============================================================================
local Actions = {}

function Actions.invCount(itemId)
  for _, item in pairs(GL.getInventory() or {}) do
    if item.id == itemId then return tonumber(item.amount) or 0 end
  end
  return 0
end

function Actions.isSeedItem(itemId)
  if not itemId or itemId == CONST.SSP_ITEM_ID or itemId % 2 ~= 1 then return false end
  if type(GL.getItemInfo) == "function" then
    local ok, info = pcall(GL.getItemInfo, itemId)
    if ok and type(info) == "table" and type(info.name) == "string" and #info.name > 0 then
      return info.name:sub(-5) == " Seed"
    end
  end
  return true
end

function Actions.findSeedOverThreshold()
  for _, item in pairs(GL.getInventory() or {}) do
    local amt = tonumber(item.amount) or 0
    if Actions.isSeedItem(item.id) and amt >= CONST.DROP_STACK_TARGET then
      return item.id
    end
  end
  return nil
end

function Actions.uniqueItemSlotCount()
  local n = 0
  for _, item in pairs(GL.getInventory() or {}) do
    if (tonumber(item.amount) or 0) > 0 then n = n + 1 end
  end
  return n
end

function Actions.consumeOneSSP()
  local me = GL.getLocal()
  if not me or not me.posX or not me.posY then return false end
  return Pacer.sendPacketRaw(false, {
    type  = 3,
    value = CONST.SSP_ITEM_ID,
    x     = tonumber(me.posX),
    y     = tonumber(me.posY),
    px    = math.floor(tonumber(me.posX) / 32),
    py    = math.floor(tonumber(me.posY) / 32),
  })
end

function Actions.dropSeedStack(seedId, amount)
  local before = Actions.invCount(seedId)
  if not Pacer.sendPacket(2, "action|drop\n|itemID|" .. seedId) then return false end
  Pacer.sleepSlice(CONST.DELAY_DROP_CONFIRM_MS)
  if not Pacer.sendPacket(2, "action|dialog_return\ndialog_name|drop_item\nitemID|" .. seedId .. "|\ncount|" .. amount) then
    return false
  end
  Pacer.sleepSlice(State.cfg.drop_ms)
  local after = Actions.invCount(seedId)
  if State.active and after < before then return true end
  logDebug("DROP", "Seed #" .. seedId .. " x" .. amount .. " belum berkurang (before=" .. before .. ", after=" .. after .. ", tileFull=" .. tostring(State.flags.tileFull) .. ")")
  return false
end

local function parseVendDialog(text)
  local xKey, yKey = "tilex", "tiley"
  if text:find("embed_data|tilex|", 1, true) then
    xKey, yKey = "tilex", "tiley"
  elseif text:find("embed_data|nx|", 1, true) then
    xKey, yKey = "nx", "ny"
  elseif text:find("embed_data|x|", 1, true) then
    xKey, yKey = "x", "y"
  end

  local stockNum = nil
  local rawCount = text:match("[Cc]ontains[^%d]*([%d,]+)")
    or text:match("[Cc]urrent [Ss]tock[^%d]*([%d,]+)")
    or text:match("[Ss]tock[^%d]*([%d,]+)")
  if rawCount then
    stockNum = tonumber((rawCount:gsub(",", "")))
  end
  return { xKey = xKey, yKey = yKey, stock = stockNum }
end

local function sendVendAddStock(vx, vy, xKey, yKey)
  return Pacer.sendPacket(2,
    "action|dialog_return\ndialog_name|vend_edit\n" .. xKey .. "|" .. vx .. "|\n" .. yKey .. "|" .. vy .. "|\nbuttonClicked|addstock\n"
  )
end

function Actions.insertSeedToVend(vx, vy, seedId)
  local before = Actions.invCount(seedId)
  if before <= 0 then return false, false end

  if not World.teleportTo(vx, vy) then
    logWarn("VEND", "Gagal TP ke vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") untuk seed #" .. seedId)
    return false, false
  end
  Pacer.sleepSlice(State.cfg.tp_vend_ms)
  if not State.active then return false, false end

  -- Cek langsung kapasitas vend (maks 5000) dari TileExtra.volume sebelum wrench
  local preVol = World.getVendVolume(vx, vy)
  if preVol ~= nil and preVol >= CONST.VEND_MAX_STOCK then
    logDebug("VEND", "Vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") sudah penuh (volume=" .. preVol .. "/" .. CONST.VEND_MAX_STOCK .. ")")
    return false, true
  end

  State.lastVendDialog = nil
  State.flags.vendFull = false
  if not Pacer.sendPacketRaw(false, {
    type = 3, value = 32, px = vx, py = vy, x = vx * 32, y = vy * 32,
  }) then
    return false, false
  end
  Pacer.sleepSlice(CONST.DELAY_VEND_WRENCH_MS)
  if not State.active then return false, false end

  local dlg = State.lastVendDialog
  if dlg and dlg.stock ~= nil and dlg.stock >= CONST.VEND_MAX_STOCK then
    logDebug("VEND", "Dialog vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") penuh (stock=" .. dlg.stock .. "/" .. CONST.VEND_MAX_STOCK .. ")")
    return false, true
  end
  if State.flags.vendFull then
    return false, true
  end

  local xKey = (dlg and dlg.xKey) or "tilex"
  local yKey = (dlg and dlg.yKey) or "tiley"
  if not sendVendAddStock(vx, vy, xKey, yKey) then
    return false, false
  end
  Pacer.sleepSlice(State.cfg.insert_vend_ms)
  if not State.active then return false, false end

  local after = Actions.invCount(seedId)
  -- Fallback jika dialog tidak tertangkap dan server memakai key x/y bukan tilex/tiley
  if after >= before and not dlg and xKey == "tilex" and not State.flags.vendFull then
    logDebug("VEND", "Retry addstock vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") pakai key x|y")
    if not sendVendAddStock(vx, vy, "x", "y") then
      return false, false
    end
    Pacer.sleepSlice(State.cfg.insert_vend_ms)
    if not State.active then return false, false end
    after = Actions.invCount(seedId)
  end

  local postVol = World.getVendVolume(vx, vy)
  if after < before then
    local nowFull = State.flags.vendFull
      or (postVol ~= nil and postVol >= CONST.VEND_MAX_STOCK)
      or (after > 0)
    logDebug("VEND", "Seed #" .. seedId .. " masuk vend (" .. (vx + 1) .. "," .. (vy + 1) .. "): " .. before .. " -> " .. after .. " (vol=" .. tostring(postVol) .. ")")
    return true, nowFull
  end

  local isFullNow = State.flags.vendFull or (postVol ~= nil and postVol >= CONST.VEND_MAX_STOCK)
  if isFullNow then
    logDebug("VEND", "Vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") terkonfirmasi penuh (vol=" .. tostring(postVol) .. ")")
    return false, true
  end

  logErr("VEND", "Gagal masukin seed #" .. seedId .. " ke vend (" .. (vx + 1) .. "," .. (vy + 1) .. ") padahal belum penuh (vol=" .. tostring(postVol) .. ", before=" .. before .. ", after=" .. after .. ", dialog=" .. tostring(dlg ~= nil) .. ")")
  return false, false
end

-- ============================================================================
-- 7. RUNNER (DROP RANGE, AUTO VEND, & SINGLE-WORKER ORCHESTRATION)
-- ============================================================================
local Runner = {}

local function moveToAvailableDropTile(rangeKey, indexKey, emptyReason, dropAmount)
  local range = State[rangeKey]
  while State.active do
    local target = range[State[indexKey]]
    if not target then return false, emptyReason end

    local standX = clampInt(target.x + CONST.DROP_STANDING_OFFSET_X, 0, CONST.WORLD_MAX_X, target.x)
    local standY = target.y
    local key = standX .. "," .. standY
    local skip = State.blockedTiles[key] or not World.isTileWalkable(standX, standY)

    if not skip and CONST.DROP_STANDING_OFFSET_X ~= 0 then
      local amt, readable = World.getTileDroppedAmount(target.x, target.y)
      if readable and (amt + (dropAmount or CONST.DROP_STACK_TARGET) > CONST.TILE_DROP_MAX_AMOUNT) then
        skip = true
      end
    end

    if skip then
      State[indexKey] = State[indexKey] + 1
      Pacer.sleepSlice(State.cfg.switch_tile_ms)
    elseif not World.teleportTo(standX, standY) then
      State.blockedTiles[key] = true
      State[indexKey] = State[indexKey] + 1
      Pacer.sleepSlice(State.cfg.switch_tile_ms)
    else
      Pacer.sleepSlice(State.cfg.tp_drop_ms)
      local lx, ly = World.dropLandingTile()
      if lx == nil or World.canDropAtLanding(lx, ly, dropAmount) then
        return true, nil
      end
      State[indexKey] = State[indexKey] + 1
      Pacer.sleepSlice(State.cfg.switch_tile_ms)
    end
  end
  return false, State.stopReason
end

local function dropSeedOnRange(seedId, amount, rangeKey, indexKey, emptyReason)
  local failsOnTile = 0
  while State.active do
    local ready, errReason = moveToAvailableDropTile(rangeKey, indexKey, emptyReason, amount)
    if not ready then
      halt(errReason)
      return false, errReason
    end

    State.flags.tileFull = false
    if Actions.dropSeedStack(seedId, amount) then
      return true, nil
    elseif not State.active then
      return false, State.stopReason
    elseif State.flags.tileFull then
      failsOnTile = 0
      notify("`4Tile [" .. (State[indexKey] - 1) .. "] penuh, pindah ke tile berikutnya")
      State[indexKey] = State[indexKey] + 1
      Pacer.sleepSlice(State.cfg.switch_tile_ms)
    else
      failsOnTile = failsOnTile + 1
      if failsOnTile >= CONST.MAX_TILE_DROP_FAILS then
        failsOnTile = 0
        notify("`4Drop gagal di tile [" .. (State[indexKey] - 1) .. "], geser ke tile berikutnya")
        State[indexKey] = State[indexKey] + 1
        Pacer.sleepSlice(State.cfg.switch_tile_ms)
      else
        Pacer.sleepSlice(CONST.DELAY_LAG_PAUSE_MS)
      end
    end
  end
  return false, State.stopReason
end

function Runner.dropAllOver200()
  while State.active do
    local seedId = Actions.findSeedOverThreshold()
    if not seedId then return true, nil end
    local ok, errReason = dropSeedOnRange(
      seedId, CONST.DROP_STACK_TARGET,
      "dropRange", "rangeIndex", "Semua tile drop (start-end) penuh"
    )
    if not ok then return false, errReason end
  end
  return false, State.stopReason
end

function Runner.dropOverflowVendSeed(seedId)
  while State.active do
    local amt = Actions.invCount(seedId)
    if amt <= 0 then return true, nil end
    local dropAmt = math.min(amt, CONST.DROP_STACK_TARGET)
    local ok, errReason = dropSeedOnRange(
      seedId, dropAmt,
      "vendDropRange", "vendDropIndex", "Semua tile drop vend-full penuh"
    )
    if not ok then return false, errReason end
  end
  return false, State.stopReason
end

function Runner.restockMatchingVends()
  local vendMap = World.scanWorldVends()
  local seedQueue = {}
  for _, item in pairs(GL.getInventory() or {}) do
    local amt = tonumber(item.amount) or 0
    if Actions.isSeedItem(item.id) and amt > 0 and vendMap[item.id] then
      seedQueue[#seedQueue + 1] = item.id
    end
  end

  local insertedKinds = 0
  for _, seedId in ipairs(seedQueue) do
    if not State.active then break end
    local sawFullVend = false
    for _, vend in ipairs(vendMap[seedId]) do
      if not State.active or Actions.invCount(seedId) <= 0 then break end
      local vkey = vend.x .. "," .. vend.y
      if State.fullVends[vkey] then
        sawFullVend = true
      else
        local ok, vendFull = Actions.insertSeedToVend(vend.x, vend.y, seedId)
        if ok then insertedKinds = insertedKinds + 1 end
        if vendFull then
          State.fullVends[vkey] = true
          sawFullVend = true
          notify("`eVend (" .. (vend.x + 1) .. "," .. (vend.y + 1) .. ") penuh, di-skip")
        end
      end
    end

    if State.active and CONST.DROP_SEED_ON_VEND_FULL and sawFullVend and Actions.invCount(seedId) > 0 then
      notify("`eVend seed #" .. seedId .. " penuh, drop sisa ke tile vend-full...")
      if not Runner.dropOverflowVendSeed(seedId) then break end
    end

    if State.active then Pacer.sleepSlice(State.cfg.next_seed_ms) end
  end
  return insertedKinds
end

local function runSspSession()
  local lastSspCount = Actions.invCount(CONST.SSP_ITEM_ID)
  local stallMs, lagRetries = 0, 0

  while State.active and lastSspCount > 0 do
    if Actions.findSeedOverThreshold() then
      if not Runner.dropAllOver200() then return end
      lastSspCount, stallMs = Actions.invCount(CONST.SSP_ITEM_ID), 0
    end

    if CONST.AUTO_VEND_ON_NEAR_FULL_INV and Actions.uniqueItemSlotCount() >= CONST.INV_NEAR_FULL_UNIQUE_ITEMS then
      notify("`eBackpack hampir penuh, auto masukin seed ke vend...")
      Runner.restockMatchingVends()
      if not State.active then return end
    end

    Actions.consumeOneSSP()
    Pacer.sleepSlice(State.cfg.consume_ms)
    if not State.active then return end

    local nowCount = Actions.invCount(CONST.SSP_ITEM_ID)
    if nowCount < lastSspCount then
      State.packsOpened = State.packsOpened + (lastSspCount - nowCount)
      lastSspCount, stallMs, lagRetries = nowCount, 0, 0
    else
      stallMs = stallMs + State.cfg.consume_ms
      if stallMs >= CONST.LAG_STALL_TIMEOUT_MS then
        lagRetries = lagRetries + 1
        if lagRetries > CONST.MAX_LAG_RETRIES then
          halt("Lag berkepanjangan saat buka SSP")
          return
        end
        notify("`eSSP tidak berkurang (lag " .. lagRetries .. "/" .. CONST.MAX_LAG_RETRIES .. "), jeda...")
        Pacer.sleepSlice(CONST.DELAY_LAG_PAUSE_MS)
        lastSspCount, stallMs = Actions.invCount(CONST.SSP_ITEM_ID), 0
      end
    end
  end

  if State.active then Runner.dropAllOver200() end
  if State.active and CONST.AUTO_VEND_AFTER_SSP_DONE then
    notify("`2SSP habis, lanjut auto masukin seed ke vend...")
    local count = Runner.restockMatchingVends()
    halt("Selesai (" .. State.packsOpened .. " SSP, " .. count .. " jenis seed masuk vend)")
  elseif State.active then
    halt("Selesai (" .. State.packsOpened .. " SSP dibuka)")
  end
end

local function resetSessionState(mode)
  State.mode = mode or "ssp"
  State.active = true
  State.stopReason = nil
  State.packsOpened = 0
  State.rangeIndex = 1
  State.vendDropIndex = 1
  State.fullVends = {}
  State.blockedTiles = {}
  State.lastVendDialog = nil
  State.flags = { tileFull = false, vendFull = false, serverWarn = false }
  State.lastPacketMs = 0
  State.burstCount = 0
  State.nilDurationMs = 0
  State.dropRange = World.buildTileRange(
    State.cfg.start_x - 1, State.cfg.start_y - 1,
    State.cfg.end_x - 1, State.cfg.end_y - 1
  )
  State.vendDropRange = World.buildTileRange(
    State.cfg.vend_drop_start_x - 1, State.cfg.vend_drop_start_y - 1,
    State.cfg.vend_drop_end_x - 1, State.cfg.vend_drop_end_y - 1
  )
end

function Runner.resetForTest()
  resetSessionState("ssp")
end

function Runner.start(mode)
  if State.workerBusy then
    logWarn("RUNNER", "Worker masih berjalan (mode=" .. tostring(State.mode) .. "), klik start(" .. tostring(mode) .. ") diabaikan")
    return
  end
  State.workerBusy = true
  resetSessionState(mode)

  if State.mode == "ssp" then
    notify("`2Mulai Auto SSP | Range (" .. State.cfg.start_x .. "," .. State.cfg.start_y .. ") -> (" .. State.cfg.end_x .. "," .. State.cfg.end_y .. ") [" .. #State.dropRange .. " tile]")
  else
    notify("`2Mulai Auto Vend (cocokkan ID seed & vend)...")
  end

  local function executeWorker()
    local ok, err = pcall(function()
      if State.mode == "vend" then
        local count = Runner.restockMatchingVends()
        if State.active then halt("Auto Vend selesai (" .. count .. " jenis seed masuk)") end
      else
        runSspSession()
      end
    end)
    State.active = false
    State.workerBusy = false
    ConfigStore.flush(true)

    if ok then
      notify("`2" .. tostring(State.stopReason or "Dihentikan"))
    else
      logErr("WORKER", tostring(err))
      notify("`4Error Worker: `o" .. tostring(err))
    end

    if type(GL.editToggle) == "function" then
      pcall(GL.editToggle, "ssp_start", false)
      pcall(GL.editToggle, "ssp_vend_start", false)
    end
  end

  if type(GL.runCoroutine) == "function" then
    local okLaunch, launchErr = pcall(GL.runCoroutine, executeWorker)
    if not okLaunch then
      State.active = false
      State.workerBusy = false
      logErr("RUNNER", "runCoroutine gagal: " .. tostring(launchErr))
      notify("`4Error runCoroutine: `o" .. tostring(launchErr))
    end
  else
    local co = coroutine.create(executeWorker)
    local ok, err = coroutine.resume(co)
    if not ok then
      State.active = false
      State.workerBusy = false
      logErr("RUNNER", "coroutine.resume gagal: " .. tostring(err))
      notify("`4Error Coroutine: `o" .. tostring(err))
    end
  end
end

function Runner.stop(expectedMode)
  if expectedMode and State.mode ~= expectedMode then return end
  if State.active then halt("Dimatikan pengguna") end
end

-- ============================================================================
-- 8. MENU UI GROWLAUNCHER & HOOK HANDLERS
-- ============================================================================
local UI = {}

local DELAY_INPUT_SPECS = {
  ssp_consume_ms     = { field = "consume_ms",     min = 50,  max = 30000 },
  ssp_tp_drop_ms     = { field = "tp_drop_ms",     min = 50,  max = 30000 },
  ssp_drop_ms        = { field = "drop_ms",        min = 100, max = 30000 },
  ssp_switch_tile_ms = { field = "switch_tile_ms", min = 50,  max = 30000 },
  ssp_tp_vend_ms     = { field = "tp_vend_ms",     min = 50,  max = 30000 },
  ssp_insert_vend_ms = { field = "insert_vend_ms", min = 50,  max = 30000 },
  ssp_next_seed_ms   = { field = "next_seed_ms",   min = 50,  max = 30000 },
}

local COORD_INPUT_SPECS = {
  ssp_start_x           = { field = "start_x",           min = 1, max = 100 },
  ssp_start_y           = { field = "start_y",           min = 1, max = 60 },
  ssp_end_x             = { field = "end_x",             min = 1, max = 100 },
  ssp_end_y             = { field = "end_y",             min = 1, max = 60 },
  ssp_vend_drop_start_x = { field = "vend_drop_start_x", min = 1, max = 100 },
  ssp_vend_drop_start_y = { field = "vend_drop_start_y", min = 1, max = 60 },
  ssp_vend_drop_end_x   = { field = "vend_drop_end_x",   min = 1, max = 100 },
  ssp_vend_drop_end_y   = { field = "vend_drop_end_y",   min = 1, max = 60 },
}

local RECORD_ENDPOINT_SPECS = {
  start      = { fx = "start_x",           fy = "start_y",           label = "Start" },
  ["end"]    = { fx = "end_x",             fy = "end_y",             label = "End" },
  vend_start = { fx = "vend_drop_start_x", fy = "vend_drop_start_y", label = "Vend Drop Start" },
  vend_end   = { fx = "vend_drop_end_x",   fy = "vend_drop_end_y",   label = "Vend Drop End" },
}

local function recordCurrentTile(endpoint)
  local spec = RECORD_ENDPOINT_SPECS[endpoint]
  if not spec then return end
  local mx, my = World.playerTile()
  if not mx or not my then
    notify("`4Karakter belum siap untuk rekam tile")
    return
  end
  local gx = clampInt(mx + 1, 1, 100, 1)
  local gy = clampInt(my + 1, 1, 60, 1)
  State.cfg[spec.fx], State.cfg[spec.fy] = gx, gy
  ConfigStore.set(spec.fx, gx)
  ConfigStore.set(spec.fy, gy)
  ConfigStore.flush(true)
  if type(GL.editValue) == "function" then
    pcall(GL.editValue, "ssp_" .. spec.fx, tostring(gx))
    pcall(GL.editValue, "ssp_" .. spec.fy, tostring(gy))
  end
  notify("`2" .. spec.label .. " direkam: (" .. gx .. ", " .. gy .. ")")
end

local function restoreDefaultDelays()
  local defaults = {
    { "consume_ms",     "ssp_consume_ms",     CONST.DELAY_CONSUME_SSP_MS },
    { "tp_drop_ms",     "ssp_tp_drop_ms",     CONST.DELAY_AFTER_TP_DROP_MS },
    { "drop_ms",        "ssp_drop_ms",        CONST.DELAY_AFTER_DROP_SEED_MS },
    { "switch_tile_ms", "ssp_switch_tile_ms", CONST.DELAY_SWITCH_FULL_TILE_MS },
    { "tp_vend_ms",     "ssp_tp_vend_ms",     CONST.DELAY_AFTER_TP_VEND_MS },
    { "insert_vend_ms", "ssp_insert_vend_ms", CONST.DELAY_INSERT_SEED_VEND_MS },
    { "next_seed_ms",   "ssp_next_seed_ms",   CONST.DELAY_CHECK_NEXT_SEED_MS },
  }
  for _, item in ipairs(defaults) do
    State.cfg[item[1]] = item[3]
    ConfigStore.set(item[1], item[3])
    if type(GL.editValue) == "function" then pcall(GL.editValue, item[2], tostring(item[3])) end
  end
  ConfigStore.flush(true)
  notify("`2Delay dikembalikan ke nilai default konstanta")
end

local function handleUIEvent(name, val)
  local key = tostring(name or "")
  if key == "ssp_start" then
    if val == true then
      Runner.start("ssp")
      if type(GL.editToggle) == "function" then pcall(GL.editToggle, "ssp_vend_start", false) end
    else
      Runner.stop("ssp")
    end
    return
  elseif key == "ssp_vend_start" then
    if val == true then
      Runner.start("vend")
      if type(GL.editToggle) == "function" then pcall(GL.editToggle, "ssp_start", false) end
    else
      Runner.stop("vend")
    end
    return
  elseif key == "ssp_reset_delays" then
    restoreDefaultDelays()
    return
  end

  local dSpec = DELAY_INPUT_SPECS[key]
  if dSpec then
    local n = clampInt(val, dSpec.min, dSpec.max, State.cfg[dSpec.field])
    State.cfg[dSpec.field] = n
    ConfigStore.set(dSpec.field, n)
    ConfigStore.flush(false)
    logDebug("UI", "Update delay " .. dSpec.field .. " = " .. n .. "ms")
    return
  end

  if State.active or State.workerBusy then
    logWarn("UI", "Input '" .. key .. "' diabaikan karena script sedang aktif")
    return
  end

  if key == "ssp_rec_start" then
    recordCurrentTile("start")
  elseif key == "ssp_rec_end" then
    recordCurrentTile("end")
  elseif key == "ssp_rec_vend_drop_start" then
    recordCurrentTile("vend_start")
  elseif key == "ssp_rec_vend_drop_end" then
    recordCurrentTile("vend_end")
  else
    local cSpec = COORD_INPUT_SPECS[key]
    if cSpec then
      local n = clampInt(val, cSpec.min, cSpec.max, State.cfg[cSpec.field])
      State.cfg[cSpec.field] = n
      ConfigStore.set(cSpec.field, n)
      ConfigStore.flush(false)
    end
  end
end

function UI.onValue(_, name, val)
  local ok, err = pcall(handleUIEvent, name, val)
  if not ok then
    logErr("UI", "OnValue('" .. tostring(name) .. "', '" .. tostring(val) .. "') error: " .. tostring(err))
    notify("`4UI Error: `o" .. tostring(err))
  end
end

local function encodeMenuWithJsonModule()
  local okJson, jsonMod = pcall(require, "json")
  if not okJson or not jsonMod then
    return nil, "require('json') gagal: " .. tostring(jsonMod)
  end
  if type(jsonMod.encode) ~= "function" then
    return nil, "json.encode bukan function (type=" .. type(jsonMod.encode) .. ")"
  end
  local payloadTbl = {
    sub_name = "Auto SSP",
    icon = "Inventory",
    menu = {
      { type = "label", text = "AUTO SSP & VEND" },
      { type = "toggle_button", text = "START / STOP AUTO SSP",  default = false, alias = "ssp_start" },
      { type = "toggle_button", text = "START / STOP AUTO VEND", default = false, alias = "ssp_vend_start" },
      { type = "divider" },
      { type = "button", text = "Record Start (Posisi Sekarang)", alias = "ssp_rec_start" },
      { type = "input_int", text = "Start X", default = tostring(State.cfg.start_x), alias = "ssp_start_x" },
      { type = "input_int", text = "Start Y", default = tostring(State.cfg.start_y), alias = "ssp_start_y" },
      { type = "button", text = "Record End (Posisi Sekarang)", alias = "ssp_rec_end" },
      { type = "input_int", text = "End X", default = tostring(State.cfg.end_x), alias = "ssp_end_x" },
      { type = "input_int", text = "End Y", default = tostring(State.cfg.end_y), alias = "ssp_end_y" },
      { type = "divider" },
      { type = "button", text = "Record Vend Drop Start (Posisi Sekarang)", alias = "ssp_rec_vend_drop_start" },
      { type = "input_int", text = "Vend Drop Start X", default = tostring(State.cfg.vend_drop_start_x), alias = "ssp_vend_drop_start_x" },
      { type = "input_int", text = "Vend Drop Start Y", default = tostring(State.cfg.vend_drop_start_y), alias = "ssp_vend_drop_start_y" },
      { type = "button", text = "Record Vend Drop End (Posisi Sekarang)", alias = "ssp_rec_vend_drop_end" },
      { type = "input_int", text = "Vend Drop End X", default = tostring(State.cfg.vend_drop_end_x), alias = "ssp_vend_drop_end_x" },
      { type = "input_int", text = "Vend Drop End Y", default = tostring(State.cfg.vend_drop_end_y), alias = "ssp_vend_drop_end_y" },
      { type = "divider" },
      { type = "input_int", text = "Delay Buka SSP (ms)",         default = tostring(State.cfg.consume_ms),     alias = "ssp_consume_ms" },
      { type = "input_int", text = "Delay TP Tile Drop (ms)",     default = tostring(State.cfg.tp_drop_ms),     alias = "ssp_tp_drop_ms" },
      { type = "input_int", text = "Delay Drop 200 Seed (ms)",    default = tostring(State.cfg.drop_ms),        alias = "ssp_drop_ms" },
      { type = "input_int", text = "Delay Pindah Tile Penuh (ms)",default = tostring(State.cfg.switch_tile_ms), alias = "ssp_switch_tile_ms" },
      { type = "input_int", text = "Delay TP ke Vend (ms)",       default = tostring(State.cfg.tp_vend_ms),     alias = "ssp_tp_vend_ms" },
      { type = "input_int", text = "Delay Masukin Seed Vend (ms)",default = tostring(State.cfg.insert_vend_ms), alias = "ssp_insert_vend_ms" },
      { type = "input_int", text = "Delay Cek Seed Berikut (ms)", default = tostring(State.cfg.next_seed_ms),   alias = "ssp_next_seed_ms" },
      { type = "button", text = "Reset Delay ke Default", alias = "ssp_reset_delays" },
    },
  }
  local okEnc, encoded = pcall(jsonMod.encode, payloadTbl)
  if not okEnc or type(encoded) ~= "string" or #encoded == 0 then
    local okMethod, encodedMethod = pcall(function() return jsonMod:encode(payloadTbl) end)
    if okMethod and type(encodedMethod) == "string" and #encodedMethod > 0 then
      return encodedMethod, nil
    end
    return nil, "json.encode gagal (dot=" .. tostring(encoded) .. ", colon=" .. tostring(encodedMethod) .. ")"
  end
  return encoded, nil
end

function UI.register()
  if type(GL.addCategory) ~= "function" or type(GL.addIntoModule) ~= "function" then
    local msg = "API addCategory/addIntoModule tidak tersedia (addCategory=" .. type(GL.addCategory) .. ", addIntoModule=" .. type(GL.addIntoModule) .. ")"
    logErr("UI", msg)
    notify("`4" .. msg)
    return false
  end

  if type(UserInterface) ~= "table" then
    local okReq, reqRes = pcall(require, "UserInterface")
    if okReq and type(reqRes) == "table" then
      UserInterface = reqRes
      logDebug("UI", "UserInterface dimuat lewat require('UserInterface')")
    else
      logDebug("UI", "Global UserInterface tidak ada (type=" .. type(UserInterface) .. "), require('UserInterface'): " .. tostring(reqRes))
    end
  end

  local jsonPayload, uiSource = nil, "unknown"
  if type(UserInterface) == "table" and type(UserInterface.new) == "function" then
    local okBuild, builtJson = pcall(function()
      local ui = UserInterface.new("Auto SSP", "Inventory")
      ui:addLabelApp("Auto SSP & Vend", "Inventory")
      ui:addToggleButton("START / STOP AUTO SSP", false, "ssp_start")
      ui:addToggleButton("START / STOP AUTO VEND", false, "ssp_vend_start")
      ui:addDivider()
      ui:addLabel("Rekam Tile Drop Start & End (1-100 / 1-60)")
      ui:addButton("Record Start (Posisi Sekarang)", "ssp_rec_start")
      ui:addInputInt("Start X", tostring(State.cfg.start_x), "X1", "1 - 100", "Place", "ssp_start_x")
      ui:addInputInt("Start Y", tostring(State.cfg.start_y), "Y1", "1 - 60",  "Place", "ssp_start_y")
      ui:addButton("Record End (Posisi Sekarang)", "ssp_rec_end")
      ui:addInputInt("End X",   tostring(State.cfg.end_x),   "X2", "1 - 100", "Place", "ssp_end_x")
      ui:addInputInt("End Y",   tostring(State.cfg.end_y),   "Y2", "1 - 60",  "Place", "ssp_end_y")
      ui:addDivider()
      ui:addLabel("Rekam Tile Drop Saat Vend Full (1-100 / 1-60)")
      ui:addButton("Record Vend Drop Start (Posisi Sekarang)", "ssp_rec_vend_drop_start")
      ui:addInputInt("Vend Drop Start X", tostring(State.cfg.vend_drop_start_x), "VX1", "1 - 100", "Place", "ssp_vend_drop_start_x")
      ui:addInputInt("Vend Drop Start Y", tostring(State.cfg.vend_drop_start_y), "VY1", "1 - 60",  "Place", "ssp_vend_drop_start_y")
      ui:addButton("Record Vend Drop End (Posisi Sekarang)", "ssp_rec_vend_drop_end")
      ui:addInputInt("Vend Drop End X",   tostring(State.cfg.vend_drop_end_x),   "VX2", "1 - 100", "Place", "ssp_vend_drop_end_x")
      ui:addInputInt("Vend Drop End Y",   tostring(State.cfg.vend_drop_end_y),   "VY2", "1 - 60",  "Place", "ssp_vend_drop_end_y")
      ui:addDivider()
      ui:addLabel("Setting Delay (ms)")
      ui:addInputInt("Delay Buka SSP (ms)",         tostring(State.cfg.consume_ms),     "ms", tostring(CONST.DELAY_CONSUME_SSP_MS),     "Timer", "ssp_consume_ms")
      ui:addInputInt("Delay TP Tile Drop (ms)",     tostring(State.cfg.tp_drop_ms),     "ms", tostring(CONST.DELAY_AFTER_TP_DROP_MS),   "Timer", "ssp_tp_drop_ms")
      ui:addInputInt("Delay Drop 200 Seed (ms)",    tostring(State.cfg.drop_ms),        "ms", tostring(CONST.DELAY_AFTER_DROP_SEED_MS), "Timer", "ssp_drop_ms")
      ui:addInputInt("Delay Pindah Tile Penuh (ms)",tostring(State.cfg.switch_tile_ms), "ms", tostring(CONST.DELAY_SWITCH_FULL_TILE_MS),"Timer", "ssp_switch_tile_ms")
      ui:addInputInt("Delay TP ke Vend (ms)",       tostring(State.cfg.tp_vend_ms),     "ms", tostring(CONST.DELAY_AFTER_TP_VEND_MS),   "Timer", "ssp_tp_vend_ms")
      ui:addInputInt("Delay Masukin Seed Vend (ms)",tostring(State.cfg.insert_vend_ms), "ms", tostring(CONST.DELAY_INSERT_SEED_VEND_MS),"Timer", "ssp_insert_vend_ms")
      ui:addInputInt("Delay Cek Seed Berikut (ms)", tostring(State.cfg.next_seed_ms),   "ms", tostring(CONST.DELAY_CHECK_NEXT_SEED_MS), "Timer", "ssp_next_seed_ms")
      ui:addButton("Reset Delay ke Default", "ssp_reset_delays")
      return ui:generateJSON()
    end)
    if okBuild and type(builtJson) == "string" and #builtJson > 0 then
      jsonPayload = builtJson
      uiSource = "UserInterface"
    else
      logErr("UI", "UserInterface build/generateJSON gagal: " .. tostring(builtJson) .. " — mencoba fallback json")
    end
  end

  if not jsonPayload then
    local enc, encErr = encodeMenuWithJsonModule()
    if not enc then
      logErr("UI", "Fallback JSON gagal: " .. tostring(encErr))
      notify("`4Gagal buat menu UI: " .. tostring(encErr))
      return false
    end
    jsonPayload = enc
    uiSource = "json"
  end

  local okCat, errCat = pcall(GL.addCategory, "Auto SSP", "Inventory")
  if not okCat then
    logErr("UI", "addCategory('Auto SSP', 'Inventory') gagal: " .. tostring(errCat))
    notify("`4addCategory gagal: " .. tostring(errCat))
    return false
  end

  local okMod, errMod = pcall(GL.addIntoModule, jsonPayload, "Auto SSP")
  if not okMod then
    logErr("UI", "addIntoModule gagal (source=" .. uiSource .. ", len=" .. #jsonPayload .. "): " .. tostring(errMod))
    notify("`4addIntoModule gagal: " .. tostring(errMod))
    return false
  end

  logDebug("UI", "Menu UI terdaftar OK (source=" .. uiSource .. ", len=" .. #jsonPayload .. ")")
  return true
end

local function matchesAny(lowerText, words)
  for _, w in ipairs(words) do
    if lowerText:find(w, 1, true) then return true end
  end
  return false
end

local function onVariant(var)
  if not State.active or not var then return false end
  local v1, v2 = var.v1, var.v2
  if type(v2) ~= "string" then return false end

  if v1 == "OnDialogRequest" then
    if v2:find("vend_edit", 1, true) then
      State.lastVendDialog = parseVendDialog(v2)
      local low = v2:lower()
      if matchesAny(low, PATTERNS.vendFull) then State.flags.vendFull = true end
      return true
    end
    if v2:find("drop_item", 1, true) then
      return true
    end
  end

  if (v1 == "OnConsoleMessage" or v1 == "OnTextOverlay" or v1 == "OnDialogRequest")
     and not v2:find("CP:", 1, true) then
    local low = v2:lower()
    if matchesAny(low, PATTERNS.tileFull) then State.flags.tileFull = true end
    if matchesAny(low, PATTERNS.vendFull) then State.flags.vendFull = true end
    if matchesAny(low, PATTERNS.slowDown) then State.flags.serverWarn = true end
    if matchesAny(low, PATTERNS.disc) then halt("Disconnect dari server") end
  end
  return false
end

-- ============================================================================
-- 9. INISIALISASI / TEST EXPORT
-- ============================================================================
if _G.__SSP_AUTO_TEST then
  GL.addHook(onVariant, "onvariant")
  return {
    CONST = CONST,
    State = State,
    Pacer = Pacer,
    World = World,
    Actions = Actions,
    Runner = Runner,
    UI = UI,
  }
end

local function hasRequiredApi()
  local required = { "log", "getLocal", "getInventory", "getObjectList", "findPath", "sendPacket", "sendPacketRaw", "addHook", "sleep" }
  local missing = {}
  for _, name in ipairs(required) do
    if type(GL[name]) ~= "function" then
      missing[#missing + 1] = name .. "(" .. type(GL[name]) .. ")"
    end
  end
  if #missing > 0 then
    local msg = "API wajib tidak ditemukan: " .. table.concat(missing, ", ")
    logErr("INIT", msg)
    notify("`4" .. msg)
    return false
  end
  logDebug("INIT", "Semua API wajib tersedia")
  return true
end

if hasRequiredApi() then
  local okVar, errVar = pcall(GL.addHook, onVariant, "onvariant")
  if okVar then
    logDebug("HOOK", "Hook 'onvariant' terdaftar")
  else
    logErr("HOOK", "Gagal daftar hook 'onvariant': " .. tostring(errVar))
    OnVariant = onVariant
  end

  local okVal, errVal = pcall(GL.addHook, UI.onValue, "onvalue")
  if okVal then
    logDebug("HOOK", "Hook 'onvalue' terdaftar")
  else
    logWarn("HOOK", "Gagal daftar hook 'onvalue' (" .. tostring(errVal) .. "), fallback ke global OnValue")
    OnValue = UI.onValue
    onValue = UI.onValue
  end

  if type(GL.applyHook) == "function" then
    local okApply, errApply = pcall(GL.applyHook)
    if okApply then
      logDebug("HOOK", "applyHook() dipanggil")
    else
      logWarn("HOOK", "applyHook() error: " .. tostring(errApply))
    end
  end

  UI.register()
end
