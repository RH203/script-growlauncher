-- Unit tests for ssp_auto.lua (clean modular GrowLauncher architecture)

local function assert_eq(actual, expected, msg)
  if actual ~= expected then
    error(string.format("ASSERTION FAILED: %s (expected %s, got %s)", tostring(msg), tostring(expected), tostring(actual)), 2)
  end
end

local function assert_true(cond, msg)
  if not cond then
    error("ASSERTION FAILED: " .. tostring(msg), 2)
  end
end

local function setupMockEnv()
  local env = {
    clockMs = 10000,
    player = { posX = 10 * 32, posY = 20 * 32, isLeft = false },
    inventory = {},
    objects = {},
    tiles = {},
    packets = {},
    rawPackets = {},
    teleports = {},
    sleeps = {},
    prefsStore = {},
    uiEdits = {},
    addedModules = {},
    hooks = {},
    logs = {},
    coroutineCount = 0,
    onSendPacketHook = nil,
    onSendRawHook = nil,
  }

  _G.__SSP_AUTO_TEST = true

  package.loaded["preferences"] = {
    new = function(_, _)
      return {
        get = function(_, k, d)
          if env.prefsStore[k] ~= nil then return env.prefsStore[k] end
          return d
        end,
        set = function(_, k, v) env.prefsStore[k] = v end,
        save = function(_) end,
      }
    end
  }

  package.loaded["json"] = {
    encode = function(_, tbl)
      return tostring(tbl and tbl.sub_name or "ui")
    end
  }

  _G.UserInterface = {
    new = function(name, icon)
      local obj = { sub_name = name, icon = icon, items = {} }
      local function chain(kind)
        return function(self, ...)
          self.items[#self.items + 1] = { kind = kind, args = { ... } }
          return self
        end
      end
      obj.addLabel = chain("label")
      obj.addDivider = chain("divider")
      obj.addToggleButton = chain("toggle_button")
      obj.addButton = chain("button")
      obj.addInputInt = chain("input_int")
      obj.generateJSON = function(self) return '{"sub_name":"' .. self.sub_name .. '"}' end
      return obj
    end
  }

  _G.log = function(msg) table.insert(env.logs, tostring(msg)) end
  _G.getLocal = function() return env.player end
  _G.getInventory = function() return env.inventory end
  _G.getObjectList = function() return env.objects end
  _G.getTile = function(x, y)
    for _, t in ipairs(env.tiles) do
      if t.x == x and t.y == y then return t end
    end
    return { x = x, y = y, fg = 0, bg = 0, collidable = false }
  end
  _G.getTiles = function() return env.tiles end
  _G.getTime = function() return env.clockMs end
  _G.sleep = function(ms)
    env.clockMs = env.clockMs + ms
    table.insert(env.sleeps, ms)
  end
  _G.FindPath = function(x, y)
    table.insert(env.teleports, { x = x, y = y, t = env.clockMs })
    if env.player then
      env.player.posX = x * 32
      env.player.posY = y * 32
    end
    return true
  end
  _G.sendPacket = function(ptype, pkt)
    table.insert(env.packets, { type = ptype, pkt = pkt, t = env.clockMs })
    if env.onSendPacketHook then env.onSendPacketHook(ptype, pkt, env) end
  end
  _G.sendPacketRaw = function(flag, pkt)
    local copy = {}
    for k, v in pairs(pkt) do copy[k] = v end
    table.insert(env.rawPackets, { flag = flag, pkt = copy, t = env.clockMs })
    if env.onSendRawHook then env.onSendRawHook(flag, copy, env) end
  end
  _G.sendVariant = function(_) end
  _G.addHook = function(fn, name) env.hooks[name] = fn end
  _G.editValue = function(k, v) env.uiEdits[k] = v end
  _G.editToggle = function(k, v) env.uiEdits[k] = v end
  _G.addCategory = function() end
  _G.addIntoModule = function(json, cat)
    if env.onAddIntoModule then env.onAddIntoModule(json, cat) end
    table.insert(env.addedModules, { json = json, cat = cat })
  end
  _G.runCoroutine = function(fn)
    if env.onRunCoroutine then return env.onRunCoroutine(fn) end
    env.coroutineCount = env.coroutineCount + 1
    local co = coroutine.create(fn)
    local ok, err = coroutine.resume(co)
    if not ok then error(err) end
  end

  local module = dofile("ssp_auto.lua")
  return env, module
end

-- TEST 1: World.buildTileRange supports forward, backward, single, and multi-row
local function test_tile_range_builder()
  local _, m = setupMockEnv()

  local fwd = m.World.buildTileRange(10, 20, 13, 20)
  assert_eq(#fwd, 4, "forward count")
  assert_eq(fwd[1].x, 10, "fwd[1].x")
  assert_eq(fwd[4].x, 13, "fwd[4].x")

  local bwd = m.World.buildTileRange(13, 20, 10, 20)
  assert_eq(#bwd, 4, "backward count")
  assert_eq(bwd[1].x, 13, "bwd[1].x")
  assert_eq(bwd[2].x, 12, "bwd[2].x")
  assert_eq(bwd[4].x, 10, "bwd[4].x")

  local single = m.World.buildTileRange(7, 8, 7, 8)
  assert_eq(#single, 1, "single count")
  assert_eq(single[1].x, 7, "single[1].x")
  assert_eq(single[1].y, 8, "single[1].y")

  local grid = m.World.buildTileRange(10, 20, 11, 19)
  assert_eq(#grid, 4, "grid count")
  assert_eq(grid[3].x, 10, "grid[3].x")
  assert_eq(grid[3].y, 19, "grid[3].y")
  assert_eq(grid[4].x, 11, "grid[4].x")
  assert_eq(grid[4].y, 19, "grid[4].y")
  print("PASS: test_tile_range_builder")
end

-- TEST 2: Drop 200 advances [0] -> [1] when tile is full and stops when end tile is full
local function test_drop_200_advance_on_full()
  local env, m = setupMockEnv()
  env.player.posX, env.player.posY = 10 * 32, 20 * 32
  m.UI.onValue(0, "ssp_rec_start", true)
  env.player.posX, env.player.posY = 11 * 32, 20 * 32
  m.UI.onValue(0, "ssp_rec_end", true)

  -- Landing tile (11,20) for standing tile (10,20) facing right is already at 3900 (>4000 with +200)
  env.objects = {
    { itemid = 3, amount = 3900, posX = 11 * 32, posY = 20 * 32 },
  }
  env.inventory = { { id = 3, amount = 200 } }

  local dropped = false
  env.onSendPacketHook = function(_, pkt)
    if pkt:find("dialog_name|drop_item", 1, true) then
      env.inventory[1].amount = 0
      dropped = true
    end
  end

  m.Runner.resetForTest()
  local ok = m.Runner.dropAllOver200()
  assert_true(ok, "drop succeeds on tile [1]")
  assert_true(dropped, "drop_item packet sent")
  assert_eq(env.teleports[#env.teleports].x, 11, "teleported to second tile x=11")
  assert_eq(env.teleports[#env.teleports].y, 20, "teleported to second tile y=20")

  -- Simulate remaining tile also rejected via OnVariant
  env.inventory = { { id = 3, amount = 200 } }
  env.objects = {}
  env.onSendPacketHook = function(_, pkt)
    if pkt:find("dialog_name|drop_item", 1, true) then
      env.hooks["onvariant"]({ v1 = "OnTextOverlay", v2 = "Too many items here!" })
    end
  end
  local ok2, reason = m.Runner.dropAllOver200()
  assert_eq(ok2, false, "stops when range exhausted")
  assert_true(tostring(reason):find("penuh", 1, true) ~= nil, "reason mentions penuh")
  print("PASS: test_drop_200_advance_on_full")
end

-- TEST 3: Auto Vend matches seed ID to tile.extra.vend_item, drops overflow on vend full using range
local function test_auto_vend_restock()
  local env, m = setupMockEnv()
  -- Record Vend-Full Drop Start (14,25 -> 15,25 in 0-based)
  env.player.posX, env.player.posY = 14 * 32, 25 * 32
  m.UI.onValue(0, "ssp_rec_vend_drop_start", true)
  env.player.posX, env.player.posY = 15 * 32, 25 * 32
  m.UI.onValue(0, "ssp_rec_vend_drop_end", true)
  assert_eq(m.State.cfg.vend_drop_start_x, 15, "vend_drop_start_x recorded (1-based)")
  assert_eq(m.State.cfg.vend_drop_end_x, 16, "vend_drop_end_x recorded (1-based)")

  -- Make landing tile for [0] (14,25 -> landing 15,25) almost full (3950 + 120 > 4000) so it advances to [1] (15,25)
  env.objects = {
    { itemid = 5, amount = 3950, posX = 15 * 32, posY = 25 * 32 },
  }
  env.tiles = {
    { x = 20, y = 30, fg = 2978, collidable = false, extra = { vend_item = 3, volume = 1200 } },
    { x = 22, y = 30, fg = 2978, collidable = false, extra = { vend_item = 5, volume = 5000 } },
    { x = 25, y = 30, fg = 2978, collidable = false, extra = { vend_item = 999, volume = 0 } },
  }
  env.inventory = {
    { id = 5706, amount = 10 }, -- SSP pack must be skipped
    { id = 3, amount = 45 },    -- matching vend (20,30), volume 1200 < 5000 -> insert via tilex|tiley
    { id = 5, amount = 120 },   -- matching vend (22,30), volume 5000 -> detected full before wrench, drop 120 at [1] (15,25)
    { id = 7, amount = 30 },    -- no vend in world
  }

  local wrenched, stocked, overflowDrops = {}, {}, {}
  env.onSendRawHook = function(_, pkt)
    if pkt.type == 3 and pkt.value == 32 then
      table.insert(wrenched, { px = pkt.px, py = pkt.py })
    end
  end
  env.onSendPacketHook = function(_, pkt)
    if pkt:find("dialog_name|vend_edit", 1, true) and pkt:find("buttonClicked|addstock", 1, true) then
      local vx = tonumber(pkt:match("tilex|(%d+)") or pkt:match("x|(%d+)"))
      local vy = tonumber(pkt:match("tiley|(%d+)") or pkt:match("y|(%d+)"))
      table.insert(stocked, { x = vx, y = vy, hasTileX = pkt:find("tilex|", 1, true) ~= nil })
      if vx == 20 then
        env.inventory[2].amount = 0
      end
    elseif pkt:find("dialog_name|drop_item", 1, true) then
      local itemID = tonumber(pkt:match("itemID|(%d+)"))
      local count = tonumber(pkt:match("count|(%d+)"))
      table.insert(overflowDrops, { id = itemID, count = count, x = env.player.posX / 32, y = env.player.posY / 32 })
      for _, it in ipairs(env.inventory) do
        if it.id == itemID then it.amount = 0 end
      end
    end
  end

  m.Runner.resetForTest()
  local inserted = m.Runner.restockMatchingVends()
  assert_eq(inserted, 1, "one seed type restocked")
  assert_eq(#wrenched, 1, "only non-full vend (20,30) wrenched; 5k vend (22,30) detected full from volume")
  assert_eq(#stocked, 1, "sent addstock only to non-full vend (20,30)")
  assert_true(stocked[1].hasTileX, "uses tilex|tiley format by default")
  assert_eq(#overflowDrops, 1, "dropped overflow seed when vend volume == 5000")
  assert_eq(overflowDrops[1].id, 5, "overflow dropped seed id=5")
  assert_eq(overflowDrops[1].count, 120, "overflow dropped seed count=120")
  assert_eq(overflowDrops[1].x, 15, "advanced past full tile [0] to [1] x=15")
  assert_eq(overflowDrops[1].y, 25, "advanced to [1] y=25")
  for _, tp in ipairs(env.teleports) do
    assert_true(tp.x ~= 25, "never TP to unmatched vend (25,30)")
  end

  -- Second pass skips full vend (22,30)
  stocked = {}
  m.Runner.restockMatchingVends()
  assert_eq(#stocked, 0, "full vend skipped")

  -- Case: non-full vend (volume=100) fails to accept seed -> must NOT mark full or drop seeds
  local envErr, mErr = setupMockEnv()
  envErr.tiles = {
    { x = 18, y = 22, fg = 2978, collidable = false, extra = { vend_item = 3, volume = 100 } },
  }
  envErr.inventory = { { id = 3, amount = 40 } }
  local droppedOnErr = false
  envErr.onSendPacketHook = function(_, pkt)
    if pkt:find("dialog_name|drop_item", 1, true) then droppedOnErr = true end
  end
  mErr.Runner.resetForTest()
  local insErr = mErr.Runner.restockMatchingVends()
  assert_eq(insErr, 0, "0 inserted when addstock fails")
  assert_eq(mErr.State.fullVends["18,22"], nil, "non-full vend (vol=100) must NOT be marked full")
  assert_eq(droppedOnErr, false, "must NOT drop seed when vend is not full")
  assert_eq(envErr.inventory[1].amount, 40, "seed kept in inventory on non-full error")
  print("PASS: test_auto_vend_restock")
end

-- TEST 4: Record Start/End, UI Delay Settings, Pacing, and Anti-Leak Guards
local function test_ui_pacing_and_guards()
  local env, m = setupMockEnv()

  env.player.posX, env.player.posY = 41 * 32, 24 * 32
  m.UI.onValue(0, "ssp_rec_start", true)
  assert_eq(m.State.cfg.start_x, 42, "start_x recorded (1-based)")
  assert_eq(m.State.cfg.start_y, 25, "start_y recorded (1-based)")

  env.player.posX, env.player.posY = 38 * 32, 24 * 32
  m.UI.onValue(0, "ssp_rec_end", true)
  assert_eq(m.State.cfg.end_x, 39, "end_x recorded (1-based)")
  assert_eq(m.State.cfg.end_y, 25, "end_y recorded (1-based)")

  m.UI.onValue(1, "ssp_tp_vend_ms", 550)
  m.UI.onValue(1, "ssp_insert_vend_ms", 750)
  m.UI.onValue(1, "ssp_next_seed_ms", 410)
  assert_eq(m.State.cfg.tp_vend_ms, 550, "tp_vend_ms updated")
  assert_eq(m.State.cfg.insert_vend_ms, 750, "insert_vend_ms updated")
  assert_eq(m.State.cfg.next_seed_ms, 410, "next_seed_ms updated")

  -- Packet rate limiter + burst cooldown
  m.Runner.resetForTest()
  local prevTime = env.clockMs
  local prevSleeps = #env.sleeps
  local totalBurstPackets = m.CONST.BURST_PACKET_LIMIT + 1
  for i = 1, totalBurstPackets do
    assert_true(m.Pacer.sendPacket(2, "action|ping|" .. i), "packet " .. i .. " sent")
    if i > 1 then
      assert_true(env.clockMs - prevTime >= m.CONST.MIN_PACKET_INTERVAL_MS, "enforces MIN_PACKET_INTERVAL_MS")
    end
    prevTime = env.clockMs
  end
  local burstWait = 0
  for i = prevSleeps + 1, #env.sleeps do burstWait = burstWait + env.sleeps[i] end
  assert_true(
    burstWait >= (m.CONST.BURST_PACKET_LIMIT - 1) * m.CONST.MIN_PACKET_INTERVAL_MS + m.CONST.DELAY_BURST_COOLDOWN_MS,
    "burst cooldown enforced"
  )

  -- Single worker guard
  m.State.workerBusy = true
  local cosBefore = env.coroutineCount
  m.UI.onValue(0, "ssp_start", true)
  assert_eq(env.coroutineCount, cosBefore, "no duplicate coroutine spawned")
  m.State.workerBusy = false
  print("PASS: test_ui_pacing_and_guards")
end

-- TEST 5: End-to-end SSP open (type=3) -> drop 200 -> auto vend restock -> cross-toggle safety
local function test_end_to_end_ssp_and_vend()
  local env, m = setupMockEnv()

  _G.editToggle = function(k, v)
    env.uiEdits[k] = v
    m.UI.onValue(0, k, v)
  end

  env.player.posX, env.player.posY = 10 * 32, 20 * 32
  m.UI.onValue(0, "ssp_rec_start", true)
  env.player.posX, env.player.posY = 12 * 32, 20 * 32
  m.UI.onValue(0, "ssp_rec_end", true)

  env.tiles = {
    { x = 30, y = 40, fg = 2978, collidable = false, extra = { vend_item = 5 } },
  }
  env.inventory = { { id = 5706, amount = 2 } }

  local opened, dropped, restocked = 0, false, false
  env.onSendRawHook = function(_, pkt)
    if pkt.type == 3 and pkt.value == 5706 then
      opened = opened + 1
      env.inventory[1].amount = env.inventory[1].amount - 1
      if opened == 1 then
        table.insert(env.inventory, { id = 3, amount = 200 })
      elseif opened == 2 then
        table.insert(env.inventory, { id = 5, amount = 18 })
      end
    end
  end
  env.onSendPacketHook = function(_, pkt)
    if pkt:find("dialog_name|drop_item", 1, true) then
      for _, it in ipairs(env.inventory) do if it.id == 3 then it.amount = 0 end end
      dropped = true
    elseif pkt:find("dialog_name|vend_edit", 1, true) and pkt:find("buttonClicked|addstock", 1, true) then
      for _, it in ipairs(env.inventory) do if it.id == 5 then it.amount = 0 end end
      restocked = true
    end
  end

  m.UI.onValue(0, "ssp_start", true)
  assert_eq(opened, 2, "all 2 SSP packs opened")
  assert_true(dropped, "seed stack 200 dropped")
  assert_true(restocked, "remaining matching seed restocked to vend")
  assert_eq(env.uiEdits["ssp_start"], false, "ssp_start toggle reset")
  print("PASS: test_end_to_end_ssp_and_vend")
end

-- TEST 6: Diagnostic error logs for UI registration, json fallback, and coroutine failure
local function test_diagnostic_logs()
  local env, m = setupMockEnv()

  -- Simulate UserInterface missing -> fallback to json.encode (dot syntax)
  _G.UserInterface = nil
  package.loaded["UserInterface"] = nil
  package.loaded["json"] = {
    encode = function(tbl)
      assert_true(type(tbl) == "table" and tbl.sub_name == "Auto SSP", "json.encode called with dot syntax")
      return '{"sub_name":"Auto SSP"}'
    end
  }
  assert_true(m.UI.register(), "UI.register succeeds via json fallback")
  local sawUiOk = false
  for _, line in ipairs(env.logs) do
    if line:find("[UI]", 1, true) and line:find("source=json", 1, true) then sawUiOk = true end
  end
  assert_true(sawUiOk, "logs clear UI registration source=json")

  -- Simulate addIntoModule error -> clear [ERR:UI] log
  local env2, m2 = setupMockEnv()
  env2.onAddIntoModule = function() error("invalid icon Inventory") end
  assert_eq(m2.UI.register(), false, "UI.register returns false when addIntoModule throws")
  local sawAddErr = false
  for _, line in ipairs(env2.logs) do
    if line:find("[ERR:UI]", 1, true) and line:find("addIntoModule gagal", 1, true) then sawAddErr = true end
  end
  assert_true(sawAddErr, "logs clear [ERR:UI] addIntoModule error")

  -- Simulate runCoroutine error -> resets State.workerBusy and logs [ERR:RUNNER]
  env2.onRunCoroutine = function() error("coroutine boom") end
  m2.UI.onValue(0, "ssp_start", true)
  assert_eq(m2.State.workerBusy, false, "workerBusy reset on runCoroutine failure")
  local sawRunErr = false
  for _, line in ipairs(env2.logs) do
    if line:find("[ERR:RUNNER]", 1, true) and line:find("coroutine boom", 1, true) then sawRunErr = true end
  end
  assert_true(sawRunErr, "logs clear [ERR:RUNNER] message")
  print("PASS: test_diagnostic_logs")
end

test_tile_range_builder()
test_drop_200_advance_on_full()
test_auto_vend_restock()
test_ui_pacing_and_guards()
test_end_to_end_ssp_and_vend()
test_diagnostic_logs()
print("ALL TESTS PASSED")
