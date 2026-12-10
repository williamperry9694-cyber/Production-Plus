-- Production Plus 0.2.5
-- Redirects the vanilla production window to a replacement with a Net view,
-- built from the game's own GUI styles. Graphs are drawn with LuaRendering on a
-- hidden surface and shown through camera elements.

local WINDOW = "pp_window"
local UNIVERSE = "__universe__"
local GRAPH_SURFACE = "pp-graphs"

-- Vanilla production graph geometry (core/prototypes/style.lua)
local GRAPH_W, GRAPH_H = 556, 200          -- px
local M_LEFT, M_BOTTOM, M_TOP, M_RIGHT = 36, 24, 12, 40   -- right margin holds line-end icons
local M_LEFT_W = 64                                         -- left margin of power graphs
local AUTO_SERIES = 5
local PX = 1 / 32                          -- tiles per px at zoom 1

local SCALES = {
  { key = "five_seconds",            label = "5s",    minutes = 5 / 60, axis = 5,    unit = "s" },
  { key = "one_minute",              label = "1m",    minutes = 1,      axis = 60,   unit = "s" },
  { key = "ten_minutes",             label = "10m",   minutes = 10,     axis = 10,   unit = "m" },
  { key = "one_hour",                label = "1h",    minutes = 60,     axis = 60,   unit = "m" },
  { key = "ten_hours",               label = "10h",   minutes = 600,    axis = 10,   unit = "h" },
  { key = "fifty_hours",             label = "50h",   minutes = 3000,   axis = 50,   unit = "h" },
  { key = "two_hundred_fifty_hours", label = "250h",  minutes = 15000,  axis = 250,  unit = "h" },
  { key = "one_thousand_hours",      label = "1000h", minutes = 60000,  axis = 1000, unit = "h" },
  { key = "all",                     label = "All" },
}
local SCALE_BY_KEY = {}
for _, s in ipairs(SCALES) do SCALE_BY_KEY[s.key] = s end

-- Tabs per view. A tab is only in Table view if it shows something different there.
local TABS = {
  columns = { "items", "fluids", "spoilage", "agriculture", "pollution" },
  table = { "items", "fluids", "spoilage", "agriculture", "power", "pollution", "evolution", "logistics" },
}

-- What a row of a given tab is: items, fluids, or pollution sources (entities/tiles).
local KIND = {}
local PL = {}   -- Pollution tab (filled in further down)
local EV = {}   -- Evolution tab (filled in further down)
local CAP = {}  -- Capacity scan for the Table view (filled in further down)
local PT = {}   -- Pollution Table view (filled in further down)
local PS = {}   -- Pollution scan: buildings, products and spawners (filled in further down)
local GR = {}   -- Map-view group sessions for power and pollution (filled in further down)
local LG = {}   -- Logistics tab (filled in further down)
local GB = {}   -- Spoilage and Agriculture tabs, spore-planet Enemy tab (filled in further down)

function KIND.proto(kind, name)
  if kind == "items" or kind == "spoilage" or kind == "agriculture" then return prototypes.item[name] end
  if kind == "fluids" then return prototypes.fluid[name] end
  return prototypes.entity[name] or prototypes.tile[name]
end

function KIND.ok(kind, name)
  if kind == "pollution" then return true end
  return KIND.proto(kind, name) ~= nil
end

function KIND.sprite(kind, name)
  local p
  if kind == "items" or kind == "spoilage" or kind == "agriculture" then p = "item/" .. name
  elseif kind == "fluids" then p = "fluid/" .. name
  else
    p = "entity/" .. name
    if not helpers.is_valid_sprite_path(p) then p = "tile/" .. name end
  end
  return helpers.is_valid_sprite_path(p) and p or "utility/questionmark"
end

-- The tabs a view shows for a planet: the Agriculture Table view is only on Gleba (spores).
function KIND.tabs(view, surface)
  local list = TABS[view] or TABS.columns
  if view ~= "table" or (surface and GB.raft_world(surface)) then return list end
  local out = {}
  for _, k in ipairs(list) do if k ~= "agriculture" then out[#out + 1] = k end end
  return out
end

function KIND.in_view(view, kind, surface)
  for _, k in ipairs(surface and KIND.tabs(view, surface) or TABS[view] or TABS.columns) do if k == kind then return true end end
  return false
end

-- Pollution and evolution are per surface: "Universe" falls back to the player's surface.
function KIND.per_surface(kind) return kind == "pollution" or kind == "evolution" or kind == "logistics" or kind == "spoilage" or kind == "agriculture" end

-- Vanilla graph line colours, in order.
local LINE_COLORS = {}
for i, c in ipairs({
  { 0, 109, 255 }, { 255, 100, 0 }, { 80, 178, 14 }, { 204, 25, 40 }, { 212, 158, 27 }, { 232, 0, 213 },
  { 0, 159, 173 }, { 133, 69, 40 }, { 137, 0, 161 }, { 83, 117, 59 }, { 224, 127, 126 }, { 142, 106, 169 },
  { 98, 172, 101 }, { 73, 123, 155 }, { 134, 129, 78 }, { 133, 104, 49 }, { 208, 104, 0 }, { 145, 75, 75 },
}) do
  LINE_COLORS[i] = { r = c[1] / 255, g = c[2] / 255, b = c[3] / 255 }
end
local CLR = {
  GRAPH_BG = { r = 0.05, g = 0.05, b = 0.05 },
  GRID = { r = 0.15, g = 0.15, b = 0.15 },
  ZERO = { r = 0.6, g = 0.6, b = 0.6 },
  LABEL = { r = 100 / 255, g = 100 / 255, b = 100 / 255 },
  BAR_IDLE = { r = 0.5, g = 0.5, b = 0.5 },
  COLOR_RED = { 1, 0.45, 0.4 },
  COLOR_GREEN = { 0.45, 1, 0.45 },
  COLOR_GREY = { 0.6, 0.6, 0.6 },
  WHITE = { 1, 1, 1 },
  SELECTED_TEXT = { 0.16, 0.11, 0.02 },
}
CLR.NET_COLORS = { [0] = CLR.COLOR_GREY, [1] = CLR.COLOR_RED, [2] = CLR.COLOR_GREEN }

local EPS = 1e-6

local PANELS = { "production", "consumption", "net" }

---------------------------------------------------------------------------
-- State
---------------------------------------------------------------------------

local function init_storage()
  storage.players = storage.players or {}
  storage.open = storage.open or {}
end

local function new_panel_state() return { quality = "separate", picks = nil, locked = false, flipped = false, order = nil } end

local function get_state(player_index)
  init_storage()
  local st = storage.players[player_index]
  if not st then
    st = {
      view = "columns",
      mode = "number",
      kind = "items",
      scale = "one_minute",
      surface = nil,
      allow_vanilla = false,
      closed_tick = nil,
    }
    storage.players[player_index] = st
  end
  st.panels = st.panels or {}
  for _, k in ipairs(PANELS) do st.panels[k] = st.panels[k] or new_panel_state() end
  st.graphs = st.graphs or {}
  st.views = st.views or {}
  st.selected = nil -- 0.1.0 leftover
  return st
end

-- Saved-data format. Bump DATA_FORMAT whenever stored state changes shape (even within
-- the same mod version): the next tick closes open windows, resets everything that is
-- rebuilt anyway (windows, graphs, scans) and validates what the player chose.
local DATA_FORMAT = 7

local function valid_key(kind, key)
  if type(key) ~= "string" then return false end
  local name, q = key:match("^(.*)|([^|]*)$")
  if not name then return false end
  if kind == "fluids" then return prototypes.fluid[name] ~= nil end
  if kind == "pollution" then return true end
  if not prototypes.item[name] then return false end
  return q == "*" or prototypes.quality[q] ~= nil
end

local function valid_quality_choice(q)
  return q == "separate" or q == "merged" or (type(q) == "string" and prototypes.quality[q] ~= nil)
end

local function migrate()
  init_storage()
  -- 0.4.0: the expanded overlay slots' place under the map bar now includes the -2, +6 that
  -- was measured in game; a player who set exactly that gets 0 instead of twice the move
  if not storage.mig_ebar then
    storage.mig_ebar = true
    for _, player in pairs(game.players) do
      pcall(function()
        local s = player.mod_settings
        if s["pp-ov-ebx"].value == -2 and s["pp-ov-eby"].value == 6 then
          s["pp-ov-ebx"] = { value = 0 }
          s["pp-ov-eby"] = { value = 0 }
        end
      end)
    end
  end
  -- windows, anchors and drawings are rebuilt on demand
  for _, player in pairs(game.players) do
    local w = player.gui.screen[WINDOW]
    if w and w.valid then w.destroy() end
    local sw = player.gui.screen.pp_settings
    if sw and sw.valid then sw.destroy() end
    local rel = player.gui.relative.pp_anchor
    if rel and rel.valid then rel.destroy() end
  end
  pcall(rendering.clear, "production-plus")
  storage.open = {}
  -- map group sessions hold groups worked out by the old version: drop them (and the cached
  -- power scan) so the overlay is rebuilt with the new rules the next time it is opened
  storage.ov_power, storage.gr_players = nil, nil
  for index, st in pairs(storage.players or {}) do
    if st.gr_map then
      st.gr_map, st.gr_draw, st.gr_text, st.gr_panel = nil, nil, nil, nil
      local p = game.get_player(index)
      local f = p and p.gui.screen[EV.P.NAME]
      if f and f.valid then f.destroy() end
    end
  end
  -- prototypes may have changed: translate again when needed
  storage.tr, storage.tr_queue, storage.tr_ids = nil, nil, nil
  -- traces from the old version may have stopped early: redo them (kept in use until replaced)
  for _, r in pairs(storage.lg_trace or {}) do r.t = -1e9 end
  storage.lg_tq_set, storage.lg_mark_lines = {}, nil
  storage.pscan_run = nil   -- scans restart; finished results are kept

  for index, st in pairs(storage.players) do
    -- transient state: always rebuilt
    st.graphs, st.views, st.power_view = {}, {}, nil
    st.buf, st.buf_sig, st.render, st.selected = nil, nil, nil, nil
    st.raw_list, st.raw_map, st.slice, st.discovered = nil, nil, nil, nil
    st.hover, st.graph_n, st.surface_names = nil, nil, nil
    st.evo_view, st.pl_sum, st.pt_view, st.pt_out, st.pt_cycle, st.pt_sp_i = nil, nil, nil, nil, nil, nil
    st.pl_sp, st.pl_sp_surface = nil, nil
    if type(st.ptsort) ~= "table" then st.ptsort = nil end
    st.allow_vanilla, st.closed_tick = false, nil
    st.settings_open, st.gear = nil, nil
    -- fallbacks only; the real values live in hidden per-player mod settings
    if st.window_mode ~= "plus" and st.window_mode ~= "vanilla" and st.window_mode ~= "plus-only" then st.window_mode = nil end
    if storage.format ~= nil and storage.format < 7 then st.window_mode = nil end -- 0.2.1 test build kept it here
    if type(st.gscale) ~= "number" or st.gscale < 50 or st.gscale > 300 then st.gscale = nil end

    -- choices: keep, but only if still valid
    if st.view ~= "columns" and st.view ~= "table" then st.view = "columns" end
    if st.mode ~= "number" and st.mode ~= "percent" then st.mode = "number" end
    if st.view ~= "columns" and st.view ~= "table" then st.view = "columns" end
    if not KIND.in_view(st.view, st.kind) then st.kind = "items" end
    if not SCALE_BY_KEY[st.scale] then st.scale = "one_minute" end
    if st.surface and st.surface ~= UNIVERSE and not game.surfaces[st.surface] then st.surface = nil end
    if type(st.search) ~= "string" or st.search == "" then st.search = nil end
    if type(st.tsort) ~= "table" or not st.tsort.col then st.tsort = nil end

    local panels = type(st.panels) == "table" and st.panels or {}
    for _, k in ipairs(PANELS) do
      local p = type(panels[k]) == "table" and panels[k] or {}
      local np = new_panel_state()
      np.locked = p.locked == true
      np.flipped = p.flipped == true
      np.quality = valid_quality_choice(p.quality) and p.quality or "separate"
      if type(p.picks) == "table" then
        np.picks = {}
        for _, key in ipairs(p.picks) do
          if valid_key("items", key) or valid_key("fluids", key) then np.picks[#np.picks + 1] = key end
        end
        if #np.picks == 0 then np.picks = nil end
      end
      panels[k] = np
    end
    st.panels = panels

    if type(st.pins) == "table" then
      local pins = {}
      for _, kind in ipairs({ "items", "fluids", "pollution" }) do
        local list = {}
        for _, key in ipairs(type(st.pins[kind]) == "table" and st.pins[kind] or {}) do
          if valid_key(kind, key) then list[#list + 1] = key end
        end
        pins[kind] = list
      end
      st.pins = pins
    else
      st.pins = nil
    end

    if type(st.power) == "table" then
      local names = type(st.power.names) == "table" and st.power.names or {}
      st.power = { names = names, show_idle = st.power.show_idle == true }
    else
      st.power = nil
    end
    get_state(index)
  end
  storage.anchors_dirty = true
  storage.format = DATA_FORMAT
end

script.on_configuration_changed(migrate)

---------------------------------------------------------------------------
-- Graph surface
---------------------------------------------------------------------------

local function graph_surface()
  local s = game.surfaces[GRAPH_SURFACE]
  if not (s and s.valid) then
    s = game.create_surface(GRAPH_SURFACE, { width = 1, height = 1 })
    s.always_day = true
    for _, force in pairs(game.forces) do
      pcall(function() force.set_surface_hidden(s, true) end)
    end
  end
  return s
end

script.on_event(defines.events.on_force_created, function(e)
  local s = game.surfaces[GRAPH_SURFACE]
  if s then pcall(function() e.force.set_surface_hidden(s, true) end) end
end)

-- Each player/panel gets its own patch of the graph surface.
local function graph_origin(player_index, slot)
  return { x = 0, y = (player_index * 8 + slot) * 10 }
end


---------------------------------------------------------------------------
-- Surfaces
---------------------------------------------------------------------------

local function surface_caption(surface)
  if surface.platform then return surface.platform.name end
  if surface.planet then return surface.planet.prototype.localised_name end
  return surface.localised_name or surface.name
end

local function listed_surfaces(player)
  local list = {}
  for _, s in pairs(game.surfaces) do
    if s.valid and s.name ~= GRAPH_SURFACE then
      if s.planet then
        list[#list + 1] = s
      elseif s.platform and s.platform.force == player.force then
        list[#list + 1] = s
      end
    end
  end
  local here = player.surface
  local found = false
  for _, s in ipairs(list) do if s == here then found = true break end end
  if not found and here.name ~= GRAPH_SURFACE then table.insert(list, 1, here) end
  return list
end

local function resolve_surface(player, st)
  if st.surface == UNIVERSE then return nil end
  local s = st.surface and game.surfaces[st.surface]
  if s and s.valid then return s end
  st.surface = nil
  return player.surface
end

local function stats_list(player, st)
  local force = player.force
  local surfaces
  if KIND.per_surface(st.kind) then
    surfaces = { resolve_surface(player, st) or player.surface }
  elseif st.surface == UNIVERSE then
    surfaces = {}
    for _, s in pairs(game.surfaces) do
      if s.valid and s.name ~= GRAPH_SURFACE then surfaces[#surfaces + 1] = s end
    end
  else
    surfaces = { resolve_surface(player, st) }
  end
  local out = {}
  for _, s in ipairs(surfaces) do
    if GB.is(st.kind) then
      out[#out + 1] = GB.stats(force, s, st.kind)
    elseif st.kind == "items" then
      out[#out + 1] = GB.item_stats(force, s, st)
    elseif st.kind == "pollution" then
      out[#out + 1] = game.get_pollution_statistics(s)
    else
      out[#out + 1] = force.get_fluid_production_statistics(s)
    end
  end
  return out
end

---------------------------------------------------------------------------
-- Data
---------------------------------------------------------------------------

local function scale_minutes(scale)
  if scale.key == "all" then return math.max(game.tick, 1) / 3600 end
  return scale.minutes
end

local function read_count(stats, id, category, scale)
  if scale.key == "all" then
    if category == "input" then return stats.get_input_count(id) end
    return stats.get_output_count(id)
  end
  return stats.get_flow_count {
    name = id,
    category = category,
    precision_index = defines.flow_precision_index[scale.key],
    count = true,
  }
end

local function row_key(name, quality) return name .. "|" .. (quality or "*") end

-- Table view's "Average (1h)": net per minute over the last hour, whatever scale is shown.
function KIND.avg(stats, id)
  local sc = SCALE_BY_KEY.one_hour
  local a = 0
  for _, s in ipairs(stats) do a = a + read_count(s, id, "input", sc) - read_count(s, id, "output", sc) end
  return a / 60
end

-- Raw rows: one per (name, quality). Counts over the window + rates per minute.
local function collect(player, st, stats)
  local scale = SCALE_BY_KEY[st.scale]
  local minutes = scale_minutes(scale)
  local rows, order = {}, {}

  for _, s in ipairs(stats) do
    local keys = {}
    if st.kind == "items" then
      for _, counts in ipairs({ s.input_quality_counts, s.output_quality_counts }) do
        for q, names in pairs(counts) do
          for n in pairs(names) do keys[row_key(n, q)] = { n, q } end
        end
      end
    else
      for _, counts in ipairs({ s.input_counts, s.output_counts }) do
        for n in pairs(counts) do keys[row_key(n, nil)] = { n, nil } end
      end
    end
    for key, nq in pairs(keys) do
      local n, q = nq[1], nq[2]
      if KIND.ok(st.kind, n) then
        local id = q and { name = n, quality = q } or n
        local row = rows[key]
        if not row then
          row = { name = n, quality = q, pn = 0, cn = 0 }
          rows[key] = row
          order[#order + 1] = row
        end
        row.pn = row.pn + read_count(s, id, "input", scale)
        row.cn = row.cn + read_count(s, id, "output", scale)
      end
    end
  end

  local out = {}
  local want_avg = st.view == "table" and (st.kind == "items" or st.kind == "fluids")
  for _, row in ipairs(order) do
    if row.pn > EPS or row.cn > EPS then
      row.p, row.c = row.pn / minutes, row.cn / minutes
      row.net, row.nn = row.p - row.c, row.pn - row.cn
      row.key = row_key(row.name, row.quality)
      if want_avg then
        row.avg = KIND.avg(stats, row.quality and { name = row.name, quality = row.quality } or row.name)
      end
      out[#out + 1] = row
    end
  end
  return out
end

-- Apply a panel's quality filter: "separate", "merged", or a quality name.
local function apply_quality(rows, qsel, kind)
  if kind ~= "items" or qsel == "separate" then return rows end
  local out = {}
  if qsel == "merged" then
    local by = {}
    for _, r in ipairs(rows) do
      local m = by[r.name]
      if not m then
        m = { name = r.name, quality = nil, merged = true, pn = 0, cn = 0, p = 0, c = 0, avg = 0 }
        by[r.name] = m
        out[#out + 1] = m
      end
      m.pn, m.cn, m.p, m.c = m.pn + r.pn, m.cn + r.cn, m.p + r.p, m.c + r.c
      m.avg = m.avg + (r.avg or 0)
    end
    for _, m in ipairs(out) do
      m.net, m.nn = m.p - m.c, m.pn - m.cn
      m.key = row_key(m.name, nil)
    end
    return out
  end
  for _, r in ipairs(rows) do
    if r.quality == qsel then out[#out + 1] = r end
  end
  return out
end

local function panel_list(panel, rows)
  if GB.cur and GB.cur.kind == "spoilage" then return GB.panel_list(GB.cur, panel, rows) end
  local list = {}
  if panel == "production" then
    for _, r in ipairs(rows) do if r.pn > EPS then list[#list + 1] = r end end
    table.sort(list, function(a, b) return a.p > b.p end)
  elseif panel == "consumption" then
    for _, r in ipairs(rows) do if r.cn > EPS then list[#list + 1] = r end end
    table.sort(list, function(a, b) return a.c > b.c end)
  else
    for _, r in ipairs(rows) do if r.pn > EPS or r.cn > EPS then list[#list + 1] = r end end
    table.sort(list, function(a, b) return a.net < b.net end)
  end
  return list
end

local function zero_row(key, kind)
  local name, q = key:match("^(.*)|([^|]*)$")
  return {
    name = name, quality = (q ~= "*") and q or nil, merged = (q == "*" and kind == "items"),
    key = key, pn = 0, cn = 0, p = 0, c = 0, net = 0, nn = 0, avg = 0,
  }
end

-- Re-read the window counts for a set of raw keys (hot rows).
local function reread(st, stats, set, avgset)
  local scale = SCALE_BY_KEY[st.scale]
  local minutes = scale_minutes(scale)
  for key in pairs(set) do
    local r = st.raw_map[key]
    if r then
      local id = r.quality and { name = r.name, quality = r.quality } or r.name
      local pn, cn = 0, 0
      for _, s in ipairs(stats) do
        pn = pn + read_count(s, id, "input", scale)
        cn = cn + read_count(s, id, "output", scale)
      end
      r.pn, r.cn = pn, cn
      r.p, r.c = pn / minutes, cn / minutes
      r.net, r.nn = r.p - r.c, pn - cn
      if avgset and avgset[key] then r.avg = KIND.avg(stats, id) end
    end
  end
end

-- Sorted list for a panel, honouring flip and lock.
-- Map a pinned key to this panel's quality filter.
local function pin_key_for(key, qsel, kind)
  if kind ~= "items" or qsel == "separate" then return key end
  local name = key:match("^(.*)|[^|]*$")
  if qsel == "merged" then return name .. "|*" end
  return name .. "|" .. qsel
end

-- Sort keys for the Table view's Item column: in-game order (group, subgroup, item, quality).
local item_order_cache = {}
local function item_order(kind, name, quality)
  local ck = kind .. "|" .. name
  local base = item_order_cache[ck]
  if not base then
    local proto = KIND.proto(kind, name)
    if proto then
      base = (proto.group and proto.group.order or "") .. "|" .. (proto.subgroup and proto.subgroup.order or "") .. "|" .. (proto.order or "") .. "|" .. name
    else
      base = "~|" .. name
    end
    item_order_cache[ck] = base
  end
  local lvl = quality and prototypes.quality[quality] and prototypes.quality[quality].level or 0
  return base .. "|" .. string.format("%03d", lvl)
end

local function table_sorter(st)
  local ts = st.tsort or { col = "status", asc = true }
  local kind = st.kind
  if ts.col == "status" then
    -- worst first: short, maxed, tight, ok, piling up; within a status, the biggest deficit first
    local pl = st.pidx and game.get_player(st.pidx)
    local memo = {}
    local function o(r)
      local v = memo[r.key]
      if not v then v = KIND.ST_ORDER[KIND.status(r, pl and CAP.lookup(pl, st, r) or nil)] or 9; memo[r.key] = v end
      return v
    end
    return function(a, b)
      local x, y = o(a), o(b)
      if x ~= y then return x < y end
      if a.net ~= b.net then return a.net < b.net end
      return a.key < b.key
    end
  end
  local function val(r)
    if ts.col == "item" then return item_order(kind, r.name, r.quality)
    elseif ts.col == "p" then return r.p
    elseif ts.col == "c" then return r.c
    elseif ts.col == "pct" then return r.p > EPS and r.net / r.p or -1e18
    elseif ts.col == "avg" then return r.avg or 0
    elseif ts.col == "trend" then return r.net - (r.avg or 0)
    elseif ts.col == "head" then
      local pl = st.pidx and game.get_player(st.pidx)
      local cap = pl and CAP.lookup(pl, st, r)
      if not cap then return ts.asc and 1e18 or -1e18 end
      return cap.cap - r.p
    elseif ts.col == "cap" or ts.col == "flow" then
      local pl = st.pidx and game.get_player(st.pidx)
      local cap = pl and CAP.lookup(pl, st, r)
      if not cap then return ts.asc and 1e18 or -1e18 end
      return ts.col == "cap" and cap.cap or cap.cap - r.c
    else return r.net end
  end
  return function(a, b)
    local x, y = val(a), val(b)
    if x == y then return a.key < b.key end
    if ts.asc then return x < y end
    return x > y
  end
end

local function order_list_inner(panel, prows, pstate, kind, sorter)
  local list
  if sorter then
    list = {}
    for _, r in ipairs(prows) do if r.pn > EPS or r.cn > EPS then list[#list + 1] = r end end
    table.sort(list, sorter)
  else
    list = panel_list(panel, prows)
  end
  if pstate.flipped and not sorter then
    local rev = {}
    for i = #list, 1, -1 do rev[#rev + 1] = list[i] end
    list = rev
  end
  if not pstate.locked then return list end
  if not pstate.order then
    pstate.order = {}
    for i, r in ipairs(list) do pstate.order[i] = r.key end
    return list
  end
  local by = {}
  for _, r in ipairs(prows) do by[r.key] = r end
  local out, seen = {}, {}
  for _, k in ipairs(pstate.order) do
    out[#out + 1] = by[k] or zero_row(k, kind)
    seen[k] = true
  end
  for _, r in ipairs(list) do
    if not seen[r.key] then
      out[#out + 1] = r
      pstate.order[#pstate.order + 1] = r.key
    end
  end
  return out
end

-- Full panel order: pinned items first (in pin order, 0 if inactive), then the rest.
local function order_list(panel, prows, pstate, kind, pins, sorter)
  local list = order_list_inner(panel, prows, pstate, kind, sorter)
  if not pins or #pins == 0 then return list, {} end
  local by = {}
  for _, r in ipairs(prows) do by[r.key] = r end
  local out, pinned = {}, {}
  for _, k in ipairs(pins) do
    local pk = pin_key_for(k, pstate.quality, kind)
    if not pinned[pk] then
      pinned[pk] = true
      out[#out + 1] = by[pk] or zero_row(pk, kind)
    end
  end
  for _, r in ipairs(list) do
    if not pinned[r.key] then out[#out + 1] = r end
  end
  return out, pinned
end

-- Which rows are graphed in a panel, in colour order.
local function graphed(pstate, list)
  local out = {}
  if pstate.picks then
    local by = {}
    for _, r in ipairs(list) do by[r.key] = r end
    for _, k in ipairs(pstate.picks) do
      if by[k] then out[#out + 1] = by[k] end
    end
  else
    -- Stable default lines: an item keeps its line (and colour slot) while it stays in the
    -- top AUTO_SERIES + 4, so small ranking changes don't swap lines in and out.
    local keep_within = AUTO_SERIES + 4
    local rank = {}
    for i = 1, math.min(keep_within, #list) do rank[list[i].key] = i end
    local by = {}
    for _, r in ipairs(list) do by[r.key] = r end
    local used = {}
    for _, k in ipairs(pstate.auto or {}) do
      if #out < AUTO_SERIES and rank[k] and not used[k] then
        out[#out + 1] = by[k]
        used[k] = true
      end
    end
    for i = 1, math.min(AUTO_SERIES, #list) do
      if #out >= AUTO_SERIES then break end
      local r = list[i]
      if not used[r.key] then
        out[#out + 1] = r
        used[r.key] = true
      end
    end
    local keys = {}
    for i, r in ipairs(out) do keys[i] = r.key end
    pstate.auto = keys
  end
  return out
end

---------------------------------------------------------------------------
-- Translated names (for search and CSV). Requested once per player, in batches.
---------------------------------------------------------------------------

local TR_PER_TICK = 200

local function tr_key(kind, name)
  return (kind == "fluids" and "f:" or kind == "pollution" and "p:" or "i:") .. name
end

local function queue_translations(player)
  storage.tr = storage.tr or {}
  storage.tr_queue = storage.tr_queue or {}
  storage.tr_ids = storage.tr_ids or {}
  if storage.tr[player.index] or storage.tr_queue[player.index] then return end
  storage.tr[player.index] = {}
  local q = {}
  for name in pairs(prototypes.item) do q[#q + 1] = { "items", name } end
  for name in pairs(prototypes.fluid) do q[#q + 1] = { "fluids", name } end
  storage.tr_queue[player.index] = { list = q, i = 1 }
end

local function translation_step()
  if not storage.tr_queue then return end
  for index, q in pairs(storage.tr_queue) do
    local player = game.get_player(index)
    if not (player and player.connected) then
      -- resumes when they reconnect
    else
      storage.tr_ids[index] = storage.tr_ids[index] or {}
      local last = math.min(#q.list, q.i + TR_PER_TICK - 1)
      local strings, keys = {}, {}
      for k = q.i, last do
        local kind, name = q.list[k][1], q.list[k][2]
        local proto = KIND.proto(kind, name)
        if proto then
          strings[#strings + 1] = proto.localised_name
          keys[#keys + 1] = tr_key(kind, name)
        end
      end
      if #strings > 0 then
        local ids = player.request_translations(strings)
        for k, id in ipairs(ids or {}) do storage.tr_ids[index][id] = keys[k] end
      end
      q.i = last + 1
      if q.i > #q.list then storage.tr_queue[index] = nil end
    end
  end
  if not next(storage.tr_queue) then storage.tr_queue = nil end
end

script.on_event(defines.events.on_string_translated, function(e)
  local ids = storage.tr_ids and storage.tr_ids[e.player_index]
  local key = ids and ids[e.id]
  if not key then return end
  ids[e.id] = nil
  if e.translated and storage.tr[e.player_index] then
    storage.tr[e.player_index][key] = string.lower(e.result)
  end
end)

script.on_event(defines.events.on_player_locale_changed, function(e)
  if storage.tr then storage.tr[e.player_index] = nil end
  if storage.tr_queue then storage.tr_queue[e.player_index] = nil end
end)

local function translated(player_index, kind, name)
  local t = storage.tr and storage.tr[player_index]
  return t and t[tr_key(kind, name)]
end

local function matches_search(player_index, st, name)
  local q = st.search
  if not q or q == "" then return true end
  if string.find(name, q, 1, true) then return true end
  local t = translated(player_index, st.kind, name)
  return t ~= nil and string.find(t, q, 1, true) ~= nil
end

---------------------------------------------------------------------------
-- Formatting
---------------------------------------------------------------------------

local function commas(v)
  local s = string.format("%.1f", math.abs(v))
  local int, frac = s:match("^(%d+)(%.%d+)$")
  int = int:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", "")
  return int .. frac
end

local function short(v)
  local a = math.abs(v)
  local sign = v < 0 and "-" or ""
  if a >= 1e6 then return sign .. string.format(a >= 1e7 and "%.0fM" or "%.1fM", a / 1e6) end
  if a >= 1e3 then return sign .. string.format(a >= 1e4 and "%.0fk" or "%.1fk", a / 1e3) end
  if a >= 10 or a == 0 then return sign .. string.format("%.0f", a) end
  return sign .. string.format("%.1f", a)
end

local function fmt_amount(v) return commas(v) .. "/m" end

local function si_units(v, unit)
  local a = math.abs(v)
  local prefixes = { { 1e12, "T" }, { 1e9, "G" }, { 1e6, "M" }, { 1e3, "k" } }
  for _, p in ipairs(prefixes) do
    if a >= p[1] then return string.format("%.1f %s%s", v / p[1], p[2], unit) end
  end
  return string.format("%.0f %s", v, unit)
end
local function fmt_power(w) return si_units(w, "W") end
local function fmt_energy(j) return si_units(j, "J") end

local function fmt_duration(sec)
  sec = math.floor(sec + 0.5)
  local h, m, x = math.floor(sec / 3600), math.floor((sec % 3600) / 60), sec % 60
  if h > 0 then return string.format("%d:%02d:%02d", h, m, x) end
  return string.format("%d:%02d", m, x)
end

local function fmt_net(v)
  if math.abs(v) < 0.05 then return "0.0/m" end
  return (v > 0 and "+" or "-") .. commas(v) .. "/m"
end

local function fmt_share(v, total)
  if total <= EPS then return "0.0%" end
  return string.format("%.1f%%", v / total * 100)
end

local function fmt_net_percent(row)
  if row.p <= EPS then return "—" end
  local pct = row.net / row.p * 100
  if math.abs(pct) < 0.05 then return "0.0%" end
  return string.format("%s%.1f%%", pct > 0 and "+" or "-", math.abs(pct))
end

local function display_name(st, row)
  local proto = KIND.proto(st.kind, row.name)
  local name = proto and proto.localised_name or row.name
  if row.quality and row.quality ~= "normal" and prototypes.quality[row.quality] then
    return { "", name, " (", prototypes.quality[row.quality].localised_name, ")" }
  end
  return name
end

---------------------------------------------------------------------------
-- Graph drawing
---------------------------------------------------------------------------

local function axis_label(v)
  local a = math.abs(v)
  local sign = v < 0 and "-" or ""
  if a >= 1e3 then
    local k = a / 1e3
    return sign .. (k >= 10 and string.format("%.0fk", k) or string.format("%.1fk", k))
  end
  if a >= 10 or a == 0 then return sign .. string.format("%.0f", a) end
  return sign .. string.format("%.1f", a)
end

---------------------------------------------------------------------------
-- Graph engine
-- One point per 2 samples, smoothed over 10% of the visible range (matches
-- vanilla's look). Lines are drawn once; the camera pans every tick so the
-- graph glides. A rolling buffer of raw sample counts means only the newest
-- samples are read from the API.
---------------------------------------------------------------------------

local SAMPLES = 300
local GROUP = 2           -- samples per drawn point
local POINTS = SAMPLES / GROUP
local SMOOTH = 30         -- samples in the moving average (10% of range)
local TICKS_PER_SAMPLE = {
  five_seconds = 1, one_minute = 12, ten_minutes = 120, one_hour = 720,
  ten_hours = 7200, fifty_hours = 36000, two_hundred_fifty_hours = 180000,
  one_thousand_hours = 720000,
}
-- Left margin holds the axis labels; power labels ("100.0 MW") need more room.
local function gml(g) return g.unit == "W" and M_LEFT_W or (g.rate and M_LEFT + 16 or M_LEFT) end
-- Graph height and bottom margin: strips (pollution Table view) are shorter, and only the last shows time labels.
local function gh(g) return g.h or GRAPH_H end
local function gmb(g) return g.mb or M_BOTTOM end
KIND.CHIPS_H = 30

-- Item status in the Table view (Items, Fluids), worst first.
KIND.ST_ORDER = { short = 1, maxed = 2, tight = 3, ok = 4, piling = 5, idle = 6 }
KIND.ST_COLOR = {
  short = { 1, 0.42, 0.36 }, maxed = { 0.95, 0.65, 0.25 }, tight = { 0.95, 0.78, 0.25 },
  ok = { 0.45, 0.85, 0.35 }, piling = { 0.6, 0.75, 0.95 }, idle = { 0.55, 0.55, 0.55 },
}
function KIND.status(r, cap)
  local p, c, net = r.p or 0, r.c or 0, r.net or 0
  if p < 0.05 and c < 0.05 then return "idle" end
  -- short: a real deficit (over 2% of use) that the last hour confirms
  if net < -math.max(0.5, c * 0.02) and (r.avg or net) < 0 then return "short" end
  if cap and cap.cap > 0 and p >= cap.cap * 0.98 and net < math.max(1, c * 0.05) then return "maxed" end
  -- tight: about balanced with little room to make more (balanced with plenty of room is
  -- just demand-limited, and fine)
  if c > 0 and math.abs(net) < c * 0.05 and cap and cap.cap > 0 and (cap.cap - p) < cap.cap * 0.10 then return "tight" end
  if p > 0 and c < p * 0.05 then return "piling" end
  return "ok"
end

-- An "info" icon for panel titles: the first of these the game has (nil: none, no icon).
function KIND.info_img()
  if KIND.info_c == nil then
    KIND.info_c = false
    for _, p in ipairs({ "utility/tip_icon", "utility/info", "utility/questionmark" }) do
      if helpers.is_valid_sprite_path(p) then KIND.info_c = p break end
    end
  end
  return KIND.info_c or nil
end
KIND.MAX_PICKS = 8

-- One colour per item, the same in every panel: a key keeps its slot while it's in use;
-- when all slots are taken the one used longest ago is given away.
function KIND.color_slot(st, key)
  st.cmap = st.cmap or {}
  local m = st.cmap[st.kind]
  if not m then m = { slot = {}, t = {} }; st.cmap[st.kind] = m end
  m.t[key] = game.tick
  local s = m.slot[key]
  if s then return s end
  local used, n = {}, 0
  for k, v in pairs(m.slot) do used[v] = k; n = n + 1 end
  for i = 1, #LINE_COLORS do if not used[i] then m.slot[key] = i return i end end
  local old, ot
  for k in pairs(m.slot) do if not ot or (m.t[k] or 0) < ot then old, ot = k, m.t[k] or 0 end end
  s = m.slot[old]
  m.slot[old], m.t[old] = nil, nil
  m.slot[key] = s
  return s
end

-- Legend chips under a Columns graph: one per line, click to hide or show it.
-- The lines a Columns graph is fitted to (chips clicked), per tab and panel.
function KIND.fitsel(st, panel)
  st.fitsel = st.fitsel or {}
  local k = (st.kind or "items") .. "|" .. tostring(panel)
  local s = st.fitsel[k]
  if not s then s = {}; st.fitsel[k] = s end
  return s
end
function KIND.chips(st, view, rows, hidden)
  local fl = view.chips
  if not (fl and fl.valid) then return end
  local none = st.kind == "pollution" and view.panel == "net"   -- totals, not rows
  local sel = KIND.fitsel(st, view.panel)
  local parts = {}
  if not none then for _, r in ipairs(rows) do parts[#parts + 1] = r.key .. (hidden[r.key] and "-" or "+") .. (sel[r.key] and "*" or "") end end
  local sig = table.concat(parts, ",")
  if view.chip_sig == sig then return end
  view.chip_sig = sig
  fl.clear()
  if none then KIND.zoom_help(fl) return end
  for _, r in ipairs(rows) do
    local off = hidden[r.key] == true
    local c = fl.add { type = "flow", direction = "vertical" }
    c.style.vertical_spacing = 0
    local b = c.add { type = "sprite-button", style = "slot_button", sprite = KIND.sprite(st.kind, r.name),
      tags = { pp = "chip", key = r.key, panel = view.panel }, toggled = sel[r.key] == true,
      tooltip = { off and "production-plus.chip-tooltip-off" or "production-plus.chip-tooltip", KIND.proto(st.kind, r.name) and KIND.proto(st.kind, r.name).localised_name or r.name } }
    b.style.size = 24
    b.quality = (r.quality and r.quality ~= "normal") and r.quality or nil
    local sw = c.add { type = "progressbar", value = off and 0 or 1 }
    sw.style.width = 24
    sw.style.height = 3
    sw.style.bar_width = 3
    sw.style.color = LINE_COLORS[KIND.color_slot(st, r.key)]
  end
  KIND.zoom_help(fl)
end

function KIND.gmr(g) return g.labels and (M_RIGHT + 48) or M_RIGHT end
local function gdx(g) return (g.w - KIND.gmr(g) - gml(g)) / (POINTS - 1) end

local function graph_key(st)
  if st.kind == "logistics" then return LG.gkey(st) end
  if (st.kind == "evolution" or GB.is(st.kind) or (st.kind == "pollution" and st.view == "table")) and (st.scale == "five_seconds" or st.scale == "one_minute") then return "ten_minutes" end
  return st.scale == "all" and "one_thousand_hours" or st.scale
end

-- Filled in by the Power tab: returns { production_W, demand_W } for a custom series.
local power_sample
local function tps(st) return TICKS_PER_SAMPLE[graph_key(st)] end

local function sample_minutes(st)
  return SCALE_BY_KEY[graph_key(st)].minutes / SAMPLES
end

local function buffers(st)
  local sig = graph_key(st) .. "|" .. tostring(st.surface) .. "|" .. st.kind
  if st.buf_sig ~= sig then
    st.buf = {}
    st.buf_sig = sig
  end
  return st.buf
end

local function sample_ids(st, desc)
  if st.kind ~= "items" then return { desc.name } end
  if desc.merged then
    local ids = {}
    for q in pairs(prototypes.quality) do ids[#ids + 1] = { name = desc.name, quality = q } end
    return ids
  end
  return { { name = desc.name, quality = desc.quality } }
end

-- Bring one buffer up to sample n. Reads only what's new (plus the in-progress sample).
local function read_buffer(st, stats, desc, n)
  local bufs = buffers(st)
  local b = bufs[desc.bkey]
  if not b then
    b = { data = {} }
    bufs[desc.bkey] = b
  end
  if desc.lg then LG.read(st, desc, b, n) return end
  if desc.spf then GB.read_fresh(st, desc, b, n) return end
  if desc.pltot then PL.read_tot(st, stats, b, n) return end
  if desc.ph then PL.read_hist(st, stats, desc, b, n) return end
  if desc.pwhist then PL.pw_read(st, desc, b, n) return end
  if desc.pwacc then PL.pw_acc(st, desc, b, n) return end
  if desc.pwres then
    -- the Power tab's reserve, recorded by the mod (see PW.record)
    local rec = storage.pwr and storage.pwr[desc.where]
    local ring = rec and (rec[graph_key(st)] or rec.ten_minutes)   -- 5 s / 1 m: the finest recorded
    b.data = {}
    if ring then
      for m = n - SAMPLES - SMOOTH - GROUP, n do
        local v = ring[m]
        if v then b.data[m] = { v } end
      end
    end
    b.head = n
    return
  end
  if desc.evo then
    -- recorded by the mod every sample (see EV.record), read straight from storage
    local rec = storage.evo and storage.evo[desc.surface]
    local ring = rec and rec[graph_key(st)]
    b.data = {}
    if ring then
      for m = n - SAMPLES - SMOOTH - GROUP, n do
        local v = ring[m]
        if v then b.data[m] = { v } end
      end
    end
    b.head = n
    return
  end
  if desc.custom then
    -- sampled by the mod (no history in the game's statistics for this)
    if b.head ~= n then
      if desc.pl then b.data[n] = PL.sample(st, desc) else b.data[n] = power_sample(st, desc) end
      if b.head then
        for m = b.head - SAMPLES - SMOOTH - GROUP - 2, n - SAMPLES - SMOOTH - GROUP - 1 do b.data[m] = nil end
      end
      b.head = n
    end
    return
  end
  local k
  if not b.head or n - b.head >= SAMPLES - 2 then
    k = SAMPLES
  else
    k = math.min(SAMPLES, n - b.head + 2)
  end
  local idx = defines.flow_precision_index[graph_key(st)]
  local ids = sample_ids(st, desc)
  for i = 1, k do
    local ii, oo = 0, 0
    for _, s in ipairs(stats) do
      for _, id in ipairs(ids) do
        ii = ii + s.get_flow_count { name = id, category = "input", precision_index = idx, sample_index = i, count = true }
        oo = oo + s.get_flow_count { name = id, category = "output", precision_index = idx, sample_index = i, count = true }
      end
    end
    b.data[n - i + 1] = { ii, oo }
  end
  if b.head then
    local keep_from = n - SAMPLES - SMOOTH - GROUP
    for m = b.head - SAMPLES - SMOOTH - GROUP - k, keep_from - 1 do b.data[m] = nil end
  end
  b.head = n
end

-- Smoothed rate per minute ending at sample m (custom series: smoothed raw value, nil without data).
local function sample_value(b, m, panel, mps, desc)
  local sum, cnt = 0, 0
  local data = b.data
  local field = desc and desc.field
  if desc and desc.raw then
    local d = data[m]
    return d and d[field]
  end
  if desc and desc.peak then
    -- the highest value in the window (peak demand)
    local mx
    for j = 0, SMOOTH * 2 - 1 do
      local d = data[m - j]
      local x = d and d[field]
      if x and (not mx or x > mx) then mx = x end
    end
    return mx
  end
  if desc and desc.waste then
    -- share of what left that rotted: rotted / (rotted + used), in %
    local a, c = 0, 0
    for j = 0, SMOOTH - 1 do
      local d = data[m - j]
      if d then a, c = a + d[1], c + d[2] end
    end
    return (a + c) > 0 and a / (a + c) * 100 or 0
  end
  -- Net is smoothed over twice as long: it swings around zero, the trend is what matters
  local win = (panel == "net" and not (desc and desc.custom)) and SMOOTH * 2 or SMOOTH
  for j = 0, win - 1 do
    local d = data[m - j]
    if d and field then
      local x = d[field]
      if x then cnt, sum = cnt + 1, sum + x end
    elseif d then
      cnt = cnt + 1
      if panel == "production" then sum = sum + d[1]
      elseif panel == "consumption" then sum = sum + d[2]
      else sum = sum + d[1] - d[2] end
    end
  end
  if cnt == 0 then return (desc and desc.custom) and nil or 0 end
  if desc and desc.custom then return sum / cnt end
  return sum / (cnt * mps)
end

local function nice_step(raw)
  if raw <= 0 then return 1 end
  local mag = 10 ^ math.floor(math.log(raw, 10))
  for _, f in ipairs({ 1, 2, 2.5, 5, 10 }) do
    if raw <= f * mag then return f * mag end
  end
  return 10 * mag
end

local function destroy_graph_objects(g)
  for _, s in ipairs(g.statics or {}) do
    if s.obj.valid then s.obj.destroy() end
  end
  for _, segs in pairs(g.segs or {}) do
    for _, o in pairs(segs) do if o.valid then o.destroy() end end
  end
  for _, ic in pairs(g.icons or {}) do
    for _, o in pairs(ic.objs) do if o.valid then o.destroy() end end
  end
  for _, mk in pairs(g.marks or {}) do
    for _, o in ipairs(mk) do if o.valid then o.destroy() end end
  end
  for _, o in pairs(g.gaps or {}) do if o.valid then o.destroy() end end
  if g.xh then KIND.xh_objs_kill(g.xh) end
  KIND.pins_kill(g)
  g.statics, g.segs, g.vals, g.icons, g.marks, g.mark_t, g.gaps = {}, {}, {}, {}, {}, nil, {}
end

local function clear_graphs(st)
  if st.pw_fc then
    -- the radar forecast strip draws on graph slot 7's spot: clear it with the graphs
    for _, o in ipairs(st.pw_fc.objs or {}) do if o.valid then o.destroy() end end
    st.pw_fc = nil
  end
  if EV.vul_clear and not st.vul_map then EV.vul_clear(st) end
  if st.vul_tab or st.vul_tab_mark then EV.kill(st.vul_tab); EV.kill(st.vul_tab_mark); st.vul_tab, st.vul_tab_mark = nil, nil end
  for _, g in pairs(st.graphs or {}) do
    destroy_graph_objects(g)
    if g.fit and g.fit.valid then g.fit.destroy() end
    g.fit = nil
  end
  st.graphs = {}
end

-- q may be fractional (for panning).
local function world_x(g, o, q)
  return o.x + (gml(g) + (q - g.base) * gdx(g)) * PX
end

local function ypx(g, v)
  local y0, y1 = M_TOP, gh(g) - gmb(g)
  local lo = g.ymin or (g.signed and -g.ymax or 0)
  local f = (v - lo) / (g.ymax - lo)
  if f < 0 then f = 0 elseif f > 1 then f = 1 end
  return y1 - f * (y1 - y0)
end

-- Line style: normal, highlighted (hovered) or dimmed (something else hovered).
local function seg_style(g, si)
  local d0 = g.descs[si]
  local base = (d0 and d0.color) or LINE_COLORS[si]
  local k = math.min(2.5, 1 + ((g.zoom or 1) - 1) * 0.5)   -- zoomed in: thicker lines (up to 2.5x from 4x on)
  if d0 and d0.pl then return base, (d0.thick and 2.5 or (d0.own and 1 or 1.5)) * k end   -- totals: not tied to row hover
  local hk = g.hover   -- hovered (row or crosshair), else the lines clicked on the graph
  local desc = g.descs[si]
  if not hk then
    if not (g.sel and next(g.sel)) then return base, k end
    if desc and g.sel[desc.key] then return base, 2.5 * k end
    return { r = base.r * 0.3, g = base.g * 0.3, b = base.b * 0.3 }, k
  end
  if desc and desc.key == hk then return base, 2.5 * k end
  return { r = base.r * 0.3, g = base.g * 0.3, b = base.b * 0.3 }, k
end

local ICN = { PX = 20, GAP = 6, SPACING = 21,
  CELL_W = 270, CELL_MIN = 220, CELL_COLS = 2 }   -- (also the Columns view cells: width, narrowest, columns)

local function icon_sprite(st, desc)
  if desc.sprite then
    return helpers.is_valid_sprite_path(desc.sprite) and desc.sprite or "utility/questionmark"
  end
  return KIND.sprite(st.kind, desc.name)
end

-- Create the icon objects (sprite, optional quality badge, leader) for each series.
local function create_icons(st, g, surface, players)
  g.icons = {}
  local scale = ICN.PX / 32   -- icons render one tile (32 px) per scale unit
  for si, desc in ipairs(g.descs) do
    if not desc.noicon then
      local objs = {}
      objs.lead = rendering.draw_line { color = desc.color or LINE_COLORS[si], width = 1, from = { 0, 0 }, to = { 0, 0 }, surface = surface, players = players }
      local sc = scale * (desc.icon_scale or 1)
      objs.spr = rendering.draw_sprite { sprite = icon_sprite(st, desc), target = { 0, 0 }, x_scale = sc, y_scale = sc,
        tint = desc.icon_tint, surface = surface, players = players }
      if g.labels then
        objs.txt = rendering.draw_text { text = "", color = desc.color or LINE_COLORS[si], target = { 0, 0 }, alignment = "left",
          vertical_alignment = "middle", scale = 0.75, surface = surface, players = players }
      end
      if desc.quality and desc.quality ~= "normal" and helpers.is_valid_sprite_path("quality/" .. desc.quality) then
        objs.q = rendering.draw_sprite { sprite = "quality/" .. desc.quality, target = { 0, 0 }, x_scale = scale * 0.5, y_scale = scale * 0.5, surface = surface, players = players }
      end
      g.icons[si] = { objs = objs, y = 0, ly = 0 }
    end
  end
end

-- Recompute icon heights from each line's newest value; push apart to avoid overlap.
local function layout_icons(g, o, qh)
  local order = {}
  for si, ic in pairs(g.icons) do
    local v = g.vals[si] and g.vals[si][qh]
    if g.range then
      -- strips: a line that hasn't reached "now" (estimate before recording) has no end icon
      local on = v ~= nil
      if ic.on ~= on then
        ic.on = on
        for _, obj in pairs(ic.objs) do if obj.valid then obj.visible = on end end
      end
    end
    ic.ly = ypx(g, v or (g.ymin or 0))
    order[#order + 1] = si
  end
  table.sort(order, function(a, b) return g.icons[a].ly < g.icons[b].ly end)
  local top, bottom = ICN.PX / 2, gh(g) - gmb(g)
  local last = -1e9
  for _, si in ipairs(order) do
    local ic = g.icons[si]
    local y = math.max(ic.ly, last + ICN.SPACING, top)
    ic.y = y
    last = y
  end
  -- if pushed past the bottom, shift the stack up
  if last > bottom then
    local shift = last - bottom
    for _, si in ipairs(order) do g.icons[si].y = math.max(top, g.icons[si].y - shift) end
  end
  for si, ic in pairs(g.icons) do
    local lead = ic.objs.lead
    if lead.valid then lead.from = { world_x(g, o, qh), o.y + ic.ly * PX } end
    local t = ic.objs.txt
    if t and t.valid then
      local v = g.vals[si] and g.vals[si][qh]
      local txt = ""
      if v then
        txt = (g.signed and v > 0.05) and ("+" .. short(v)) or short(v)
        if g.descs[si] and g.descs[si].neg then txt = "−" .. short(v) end
        if g.unit == "%" then txt = string.format("%.0f%%", v) end
        if (g.zoom or 1) > 1 then
          -- cut off by the zoom: the real value, with which way it went
          local lo = g.ymin or (g.signed and -g.ymax or 0)
          if v > g.ymax then txt = "↑" .. txt elseif v < lo then txt = "↓" .. txt end
        end
      end
      if t.text ~= txt then t.text = txt end
    end
  end
end


-- The crosshair (like the game's production graph): a line down where the mouse is (its
-- column), a line from the axis to the nearest line's point at the mouse's height (its cell),
-- a dot there and the cell's tooltip with that line's value and how long ago.
KIND.XCOL = 6   -- px per hover column
KIND.XH_EASE = 0.45   -- share of the way the dot slides toward the mouse's column each tick
KIND.XH_COLOR = { r = 0.85, g = 0.85, b = 0.82, a = 0.6 }
-- The line the dot rides is highlighted (the others dimmed) like a hovered row's; leaving puts
-- back whatever was highlighted before.
function KIND.xh_restyle(g, key)
  if g.hover == key then return end
  g.hover = key
  KIND.restyle(g)
end
function KIND.restyle(g)
  for si, segs in pairs(g.segs or {}) do
    local color, width = seg_style(g, si)
    local d0 = g.descs[si]
    if not (d0 and d0.pl) then
      for _, obj in pairs(segs) do
        if obj.valid then obj.color = color; obj.width = width end
      end
      local ic = g.icons and g.icons[si]
      if ic and ic.objs.lead.valid then ic.objs.lead.color = color end
    end
  end
end
-- Lines clicked on the graph: they stay highlighted (the others dimmed) after the mouse leaves,
-- each with a dot pinned where it was clicked (it scrolls away with time).
function KIND.set_sel(g, sel)
  local parts = {}
  for k in pairs(sel or {}) do parts[#parts + 1] = k end
  table.sort(parts)
  local sig = table.concat(parts, ",")
  g.pins = sel   -- the same table as st.gsel's: pins drawn by place_statics
  if (g.sel_sig or "") == sig then return end
  g.sel_sig = sig
  g.sel = next(parts) and sel or nil
  KIND.restyle(g)
end
function KIND.gsel(st, panel, kind)
  local k = (kind or st.kind or "items") .. "|" .. tostring(panel)
  -- kept on the player's real state (the network window's pseudo-state reads through to it)
  local mt = getmetatable(st)
  local base = (mt and type(mt.__index) == "table") and mt.__index or st
  local gs = base.gsel
  if not gs then gs = {}; base.gsel = gs end
  local t = gs[k]
  if not t then t = {}; gs[k] = t end
  return t
end
-- Click on a graph: select the crosshair's line, like clicking its item in the column (several
-- at once; again to let go), but every line stays on the graph. Its slot under the graph lights.
function KIND.graph_select(st, g, key, q)
  if not (g.panel and key) then return false end
  local sel = KIND.gsel(st, g.panel, g.skind)
  local fs = KIND.fitsel(st, g.panel)
  if sel[key] then
    sel[key], fs[key] = nil, nil
  else
    local n = 0
    for _ in pairs(sel) do n = n + 1 end
    if n >= KIND.MAX_PICKS then return true end
    sel[key], fs[key] = { q = q }, true
  end
  return true
end
-- Right-click on a graph: let go of every line clicked on it.
function KIND.graph_unselect(st, g)
  if not g.panel then return false end
  local sel, fs = KIND.gsel(st, g.panel, g.skind), KIND.fitsel(st, g.panel)
  for k in pairs(sel) do sel[k], fs[k] = nil, nil end
  return true
end
-- Where pinned dots stop scrolling left (share of the plot from its left edge): + / − over the
-- graph step it from one time mark on the axis to the next, kept per graph; the reset button puts it back.
KIND.MARK, KIND.MARK_STEP = 0.1, 0.1   -- one step = one time mark on the axis (a tenth)
function KIND.mark_move(st, zk, d)
  st.gmark = st.gmark or {}
  local m = (st.gmark[zk] or KIND.MARK) + d * KIND.MARK_STEP
  m = math.max(0, math.min(0.9, math.floor(m / KIND.MARK_STEP + 0.5) * KIND.MARK_STEP))
  st.gmark[zk] = (math.abs(m - KIND.MARK) > 1e-6) and m or nil
  for _, g in pairs(KIND.all_graphs(st)) do if g.xkey == zk then g.mark = st.gmark[zk] end end
end
function KIND.pins_kill(g)
  for _, po in pairs(g.pin_objs or {}) do
    for _, o in pairs(po) do if o.valid then o.destroy() end end
  end
  g.pin_objs = nil
  if g.mark_obj and g.mark_obj.valid then g.mark_obj.destroy() end
  g.mark_obj = nil
end
KIND.PIN_LINE = { r = 0.85, g = 0.85, b = 0.82, a = 0.25 }
function KIND.pins_place(g, o, vl, at, nq, pi, tq)
  local objs = g.pin_objs or {}
  g.pin_objs = objs
  local x0, x1 = gml(g), g.w - KIND.gmr(g)
  local y0, y1 = M_TOP, gh(g) - gmb(g)
  local seen = {}
  -- the mouse over the graph: every pin follows the crosshair's line down (each on its own
  -- line); when it leaves they keep that moment, scroll left and stop at the mark
  local h = g.xh
  local fx = h and not h.hidden and h.sx and h.vl and h.vl.valid and h.sx or nil
  for si, desc in ipairs(g.descs) do
    local pin = desc.key and g.pins and g.pins[desc.key]
    if fx and pin and type(pin) ~= "table" then pin = { }; g.pins[desc.key] = pin end
    if fx and pin then pin.q = g.base + ((vl - o.x) / PX + fx - x0) / gdx(g) end
    local q = type(pin) == "table" and pin.q
    if q then
      -- graph pixel of point q: world_x(q) back through the camera's left edge
      local x = fx or (o.x + (x0 + (q - g.base) * gdx(g)) * PX - vl) / PX
      -- it doesn't scroll past the mark (10% from the left unless moved): it stops there and
      -- rides the line
      local xmin = x0 + (x1 - x0) * (g.mark or KIND.MARK)
      if x < xmin then
        x = xmin
        q = g.base + ((vl - o.x) / PX + x - x0) / gdx(g)
        pin.q = q
      end
      local qa = math.floor(q)
      local vals = g.vals[si]
      local va, vb = vals and vals[qa], vals and vals[qa + 1]
      local v = (va and vb) and (va + (vb - va) * (q - qa)) or va or vb
      if x <= x1 and v then
        seen[desc.key] = true
        local po = objs[desc.key]
        local lc = desc.color or LINE_COLORS[si]
        if not (po and po.dot and po.dot.valid) then
          if po then for _, ob in pairs(po) do if ob.valid then ob.destroy() end end end
          local surface, players, P = graph_surface(), { pi }, { 0, 0 }
          po = {
            vl = rendering.draw_line { color = KIND.PIN_LINE, width = 1, from = P, to = P, surface = surface, players = players, dash_length = 2 * PX, gap_length = 2 * PX },
            dot = rendering.draw_circle { color = lc, radius = 4 * PX, filled = true, target = P, surface = surface, players = players },
            ring = rendering.draw_circle { color = { r = 1, g = 1, b = 1, a = 0.9 }, radius = 5 * PX, width = 1, filled = false, target = P, surface = surface, players = players },
            txt = rendering.draw_text { text = "", color = lc, target = P, alignment = "left", vertical_alignment = "bottom", scale = 0.7, surface = surface, players = players },
          }
          objs[desc.key] = po
        end
        local y = ypx(g, v)
        local rv = v
        if desc.own and g.own_k and g.own_k ~= 0 then rv = (v - (g.own_off or 0)) / g.own_k end
        if desc.neg then rv = -rv end
        po.vl.from, po.vl.to = at({ x, y0 }), at({ x, y1 })
        po.vl.visible = not fx   -- following: the crosshair's own line is there
        po.dot.target, po.ring.target = at({ x, y }), at({ x, y })
        po.dot.color = lc
        local secs = math.max(0, (nq - q) * (tq or 1)) / 60
        local ago = secs < 59.5 and string.format("%ds", math.floor(secs + 0.5))
          or secs < 3600 and string.format("%.1fm", secs / 60) or string.format("%.1fh", secs / 3600)
        local right = x > x1 - 70
        po.txt.alignment = right and "right" or "left"
        po.txt.target = at({ x + (right and -6 or 6), y - 4 })
        po.txt.text = KIND.xh_value(g, rv) .. " · " .. ago
      end
    end
  end
  -- the mark itself, faint
  local xm = x0 + (x1 - x0) * (g.mark or KIND.MARK)
  if not (g.mark_obj and g.mark_obj.valid) then
    g.mark_obj = rendering.draw_line { color = { r = 0.98, g = 0.78, b = 0.45, a = 0.35 }, width = 1, from = { 0, 0 }, to = { 0, 0 },
      surface = graph_surface(), players = { pi }, dash_length = 4 * PX, gap_length = 3 * PX }
  end
  g.mark_obj.from, g.mark_obj.to = at({ xm, y0 }), at({ xm, y1 })
  for k, po in pairs(objs) do
    if not seen[k] then
      for _, ob in pairs(po) do if ob.valid then ob.destroy() end end
      objs[k] = nil
    end
  end
end
function KIND.xh_light(g, h, key)
  if not h.lit then h.lit, h.was = true, g.hover or false end
  KIND.xh_restyle(g, key)
end
function KIND.xh_unlight(g, h)
  if not h.lit then return end
  h.lit = nil
  KIND.xh_restyle(g, h.was or nil)
  h.was = nil
end
function KIND.xh_objs_kill(h)
  for _, k in ipairs({ "vl", "hl", "dot" }) do
    local o = h[k]
    if o and o.valid then o.destroy() end
    h[k] = nil
  end
end
function KIND.xh_kill(g)
  if g and g.xh then KIND.xh_unlight(g, g.xh); KIND.xh_objs_kill(g.xh); g.xh = nil end
end
-- Left a cell: hide it (moving to the next cell shows it again the same tick, no new objects).
function KIND.xh_off(st, zk)
  for _, g in pairs(KIND.all_graphs(st)) do
    local h = g.xkey == zk and g.xh
    if h then
      h.hidden, h.off_tick = true, game.tick
      h.fresh = true   -- next tick: still away, the highlight goes (moving to the next cell: no flicker)
      for _, k in ipairs({ "vl", "hl", "dot" }) do local o = h[k]; if o and o.valid then o.visible = false end end
    end
  end
end
-- The column under the mouse becomes a stack of cells; the one split before goes back.
function KIND.xh_split(st, el)
  local sp = st.gsplit
  st.gsplit = nil
  if sp and sp.el and sp.el.valid then
    local pf, idx = sp.el.parent, sp.el.get_index_in_parent()
    sp.el.destroy()
    if pf and pf.valid then
      local b = pf.add { type = "empty-widget", raise_hover_events = true, index = idx,
        tags = { pp = "gcol", zk = sp.zk, c = sp.c, w = sp.w, h = sp.h } }
      b.style.width = sp.w
      b.style.height = sp.h
    end
  end
  local fl = el.parent
  if not (fl and fl.valid) then return end
  local t = el.tags
  local idx = el.get_index_in_parent()
  el.destroy()
  local v = fl.add { type = "flow", direction = "vertical", index = idx }
  v.style.vertical_spacing = 0
  local n = KIND.BANDS
  local rh = math.floor(t.h / n)
  for i = 1, n do
    local b = v.add { type = "empty-widget", raise_hover_events = true, tags = { pp = "gband", zk = t.zk, i = i, n = n, c = t.c } }
    b.style.width = t.w
    b.style.height = (i == n) and (t.h - rh * (n - 1)) or rh
  end
  st.gsplit = { el = v, zk = t.zk, c = t.c, w = t.w, h = t.h }
end
function KIND.xh_set(player, st, zk, c, row, cell)
  local g
  for _, x in pairs(KIND.all_graphs(st)) do
    if x.xkey == zk and x.cam and x.cam.valid then g = x elseif x.xh then KIND.xh_kill(x) end
  end
  if not (g and player) then return end
  local h = g.xh or {}
  -- back after a while away: start at the mouse, no slide from where it was
  if h.hidden and game.tick - (h.off_tick or 0) > 1 then h.sx, h.sy = nil, nil end
  h.c, h.row, h.cell, h.pi, h.kind, h.tq, h.tkey, h.hidden = c, row, cell, player.index, st.kind, tps(st) * GROUP, nil, nil
  for _, k in ipairs({ "vl", "hl", "dot" }) do local o = h[k]; if o and o.valid then o.visible = true end end
  h.fresh = true   -- placed on the next tick, not the next scroll step
  g.xh = h   -- drawn by place_statics (every couple of ticks)
end
function KIND.xh_name(sprite)
  local t, n = sprite:match("^([%w%-]+)/(.+)$")
  if not t then return nil end
  local ok, r = pcall(function()
    local p = prototypes[t:gsub("%-", "_")]
    p = p and p[n]
    return p and p.localised_name
  end)
  return ok and r or nil
end
function KIND.xh_value(g, v)
  if g.unit == "W" then return fmt_power(v) end
  if g.unit == "%" then return string.format("%.0f%%", v) end
  return short(v) .. (g.rate and "/m" or "")
end
function KIND.xh_ago(ticks)
  local s = ticks / 60
  if s < 59.5 then return { "production-plus.xh-ago-s", string.format("%d", math.floor(s + 0.5)) } end
  if s < 3600 then return { "production-plus.xh-ago-m", string.format("%.1f", s / 60) } end
  return { "production-plus.xh-ago-h", string.format("%.1f", s / 3600) }
end
function KIND.xh_place(g, o, vl, at, nq)
  local h = g.xh
  h.fresh = nil
  if h.hidden then KIND.xh_unlight(g, h) return end
  local x0, x1 = gml(g), g.w - KIND.gmr(g)
  local y0, y1 = M_TOP, gh(g) - gmb(g)
  local px = (h.c - 0.5) * KIND.XCOL
  if not (px >= x0 and px <= x1 and g.ymax and g.base) then
    KIND.xh_unlight(g, h)
    KIND.xh_objs_kill(h)
    h.sx, h.sy = nil, nil
    if h.cell and h.cell.valid and h.tkey then h.cell.tooltip = ""; h.tkey = nil end
    return
  end
  -- a line's value at a graph pixel (between its points)
  local qofs = (vl - o.x) / PX - x0
  local function val(si, x)
    local q = g.base + (qofs + x) / gdx(g)
    local qa = math.floor(q)
    local fr = q - qa
    local vals = g.vals[si]
    local va, vb = vals and vals[qa], vals and vals[qa + 1]
    return (va and vb) and (va + (vb - va) * fr) or va or vb, q
  end
  -- which line: nearest the mouse's height at the mouse's column (a picked slot: that one)
  local ty = h.row and h.row * gh(g)
  local a = g.afit
  local pick = (type(a) == "string" or type(a) == "number") and a or nil
  local best, bv, bsi, q
  for si, desc in ipairs(g.descs) do
    local v, qq = val(si, px)
    q = qq
    if v then
      local y = ypx(g, v)
      local d = (pick and desc.key == pick) and -1e18 or (ty and math.abs(y - ty) or y)
      if not best or d < best then best, bv, bsi = d, v, si end
    end
  end
  if not best then
    KIND.xh_unlight(g, h)
    KIND.xh_objs_kill(h)
    h.sx, h.sy = nil, nil
    return
  end
  -- the dot slides: x eases toward the mouse's column and rides the line; switching lines,
  -- its height eases over too
  local sx = h.sx or px
  sx = sx + (px - sx) * KIND.XH_EASE
  if math.abs(px - sx) < 0.3 then sx = px end
  local lv = val(bsi, sx) or bv
  local ly = ypx(g, lv)
  local sy = h.sy or ly
  if h.lsi ~= bsi or h.ysl then
    sy = sy + (ly - sy) * KIND.XH_EASE
    h.ysl = math.abs(ly - sy) >= 0.3 or nil
    if not h.ysl then sy = ly end
  else
    sy = ly
  end
  h.sx, h.sy, h.lsi, h.q = sx, sy, bsi, q
  if sx ~= px or h.ysl then h.fresh = true end   -- keep sliding next tick
  local desc = g.descs[bsi]
  if desc.key then KIND.xh_light(g, h, desc.key) end
  local surface, players = graph_surface(), { h.pi }
  local P = { 0, 0 }
  local lc = desc.color or LINE_COLORS[bsi]
  if not (h.vl and h.vl.valid) then
    h.vl = rendering.draw_line { color = KIND.XH_COLOR, width = 1, from = P, to = P, surface = surface, players = players }
  end
  if not (h.hl and h.hl.valid) then
    h.hl = rendering.draw_line { color = KIND.XH_COLOR, width = 1, from = P, to = P, surface = surface, players = players }
  end
  if not (h.dot and h.dot.valid) then
    h.dot = rendering.draw_circle { color = lc, radius = 4 * PX, filled = true, target = P, surface = surface, players = players }
  end
  h.vl.from, h.vl.to = at({ sx, y0 }), at({ sx, y1 })
  h.hl.from, h.hl.to = at({ x0, sy }), at({ sx, sy })
  h.dot.target = at({ sx, sy })
  h.dot.color = lc
  local cell = h.cell
  if cell and cell.valid then
    local key = bsi .. ":" .. math.floor(q * 2)
    if h.tkey ~= key then
      h.tkey = key
      local v = bv
      if desc.own and g.own_k and g.own_k ~= 0 then v = (v - (g.own_off or 0)) / g.own_k end
      if desc.neg then v = -v end
      local spr = icon_sprite({ kind = h.kind }, desc)
      local name = desc.label or KIND.xh_name(spr) or ""
      cell.tooltip = { "", "[img=" .. spr .. "] ", name, "   [font=default-semibold]", KIND.xh_value(g, v), "[/font]   ",
        KIND.xh_ago(math.max(0, (nq - q) * (h.tq or 1))) }
    end
  end
end

local function place_statics(g, o, now_q)
  local vl = world_x(g, o, now_q) - (g.w - KIND.gmr(g)) * PX
  -- scroll in whole graph pixels: a camera at a fraction of a pixel makes the grid,
  -- labels and lines land differently every frame (the graph shimmers)
  vl = o.x + math.floor((vl - o.x) / PX + 0.5) * PX
  local function at(p) return { vl + p[1] * PX, o.y + p[2] * PX } end
  local x1 = g.w - KIND.gmr(g)
  for _, ic in pairs(g.icons or {}) do
    local objs = ic.objs
    if objs.lead.valid then objs.lead.to = at({ x1 + ICN.GAP, ic.y }) end
    if objs.spr.valid then objs.spr.target = at({ x1 + ICN.GAP + ICN.PX / 2 + 2, ic.y }) end
    if objs.q and objs.q.valid then objs.q.target = at({ x1 + ICN.GAP + 2 + ICN.PX / 4, ic.y + ICN.PX / 4 }) end
    if objs.txt and objs.txt.valid then objs.txt.target = at({ x1 + ICN.GAP + ICN.PX + 6, ic.y }) end
  end
  for _, s in ipairs(g.statics) do
    local obj = s.obj
    if obj.valid then
      if s.t == "rect" then
        obj.left_top = at(s.a)
        obj.right_bottom = at(s.b)
      elseif s.t == "line" then
        obj.from = at(s.a)
        obj.to = at(s.b)
      else
        obj.target = at(s.a)
      end
    end
  end
  if g.cam and g.cam.valid then
    g.cam.position = { vl + g.w * PX / 2, o.y + gh(g) * PX / 2 }
  end
  if g.xh then KIND.xh_place(g, o, vl, at, now_q) end
  if g.pins and next(g.pins) and g.base and g.ymax and g.pin_pi then KIND.pins_place(g, o, vl, at, now_q, g.pin_pi, g.pin_tq)
  elseif g.pin_objs then KIND.pins_kill(g) end
  if g.fit and g.fit.valid then
    g.fit.left_top = { vl + PX, o.y + PX }
    g.fit.right_bottom = { vl + (g.w - 1) * PX, o.y + (gh(g) - 1) * PX }
  end
end

local function draw_segment(g, o, si, q, surface, players)
  local vals = g.vals[si]
  local a, b = vals[q - 1], vals[q]
  if not (a and b) then return end
  local color, width = seg_style(g, si)
  if g.descs[si] and g.descs[si].signcolor then color = PL.sign_color(a, b) end
  local args = {
    color = color, width = width,
    from = { world_x(g, o, q - 1), o.y + ypx(g, a) * PX },
    to = { world_x(g, o, q), o.y + ypx(g, b) * PX },
    surface = surface, players = players,
  }
  if g.descs[si] and g.descs[si].dash then
    args.dash_length, args.gap_length, args.dash_offset = 3, 3, (q % 2) * 3
    local ok, obj = pcall(rendering.draw_line, args)
    if ok then g.segs[si][q] = obj return end
    args.dash_length, args.gap_length, args.dash_offset = nil, nil, nil
  end
  g.segs[si][q] = rendering.draw_line(args)
end

-- Point q uses the newest sample in its group, capped at the current sample n.
local function compute_vals(st, g, from_q, to_q, n)
  local mps = sample_minutes(st)
  local bufs = buffers(st)
  for si, desc in ipairs(g.descs) do
    local b = bufs[desc.bkey]
    g.vals[si] = g.vals[si] or {}
    if b then
      local k = desc.own and (g.own_k or 1) or 1
      local off = desc.own and (g.own_off or 0) or 0
      for q = from_q, to_q do
        local v = sample_value(b, math.min(q * GROUP + GROUP - 1, n), g.panel, mps, desc)
        if v and desc.neg then v = math.max(0, -v) end
        g.vals[si][q] = v and (v * k + off)
      end
    end
  end
end

local function window_max(g, qh, own)
  local max = 0
  for si, desc in ipairs(g.descs) do
    local vals = g.vals[si]
    if vals and (desc.own or false) == (own or false) then
      for q = qh - POINTS + 1, qh do
        local v = vals[q]
        if v then
          v = math.abs(v)
          if v > max then max = v end
        end
      end
    end
  end
  return max
end

function PL.window_min(g, qh)
  local min
  for si, desc in ipairs(g.descs) do
    local vals = g.vals[si]
    if vals and not desc.own then
      for q = qh - POINTS + 1, qh do
        local v = vals[q]
        if v and (not min or v < min) then min = v end
      end
    end
  end
  return min or 0
end

local function now_q(st)
  return game.tick / (tps(st) * GROUP)
end

-- Auto-fit (item slots picked): which lines the axis follows (true: every line, a key: that one).
function KIND.fit_follows(g, desc)
  if desc.own then return false end
  local a = g.afit
  if type(a) == "table" then return a[desc.key] == true end
  return a == true or desc.key == a
end
function KIND.fit_minmax(g, qh, all)
  local mn, mx
  for si, desc in ipairs(g.descs) do
    local vals = g.vals[si]
    if vals and (all and not desc.own or not all and KIND.fit_follows(g, desc)) then
      for q = qh - POINTS + 1, qh do
        local v = vals[q]
        if v then
          if not mn or v < mn then mn = v end
          if not mx or v > mx then mx = v end
        end
      end
    end
  end
  return mn, mx
end
KIND.BAND = { { r = 0.98, g = 0.78, b = 0.45, a = 0.75 }, { r = 0.6, g = 0.6, b = 0.58, a = 0.55 } }
-- Dotted lines on a fitted graph: where this scale's lines go (brighter) and where the next
-- finer scale's go (fainter); the graph's edges are the range two scales finer. A break mark
-- at the bottom of the axis when it doesn't start at 0.
function KIND.draw_bands(g, static, x0, x1, y1, surface, players)
  local P = { 0, 0 }
  local lo = g.ymin or (g.signed and -g.ymax or 0)
  for i, v in ipairs(g.bands) do
    if v >= lo and v <= g.ymax then
      local y = ypx(g, v)
      local args = { color = KIND.BAND[i <= 2 and 1 or 2], width = 1, from = P, to = P, surface = surface, players = players,
        dash_length = (i <= 2 and 4 or 2) * PX, gap_length = (i <= 2 and 4 or 5) * PX }
      local ok, line = pcall(rendering.draw_line, args)
      if ok then static("line", { x0, y }, { x1, y }, line) end
    end
  end
  if g.fitted and g.fitted[1] ~= 0 then
    local c = { r = 1, g = 0.75, b = 0.3, a = 0.9 }
    static("line", { x0 - 7, y1 + 3 }, { x0 - 4, y1 - 1 },
      rendering.draw_line { color = c, width = 1, from = P, to = P, surface = surface, players = players })
    static("line", { x0 - 4, y1 - 1 }, { x0 - 1, y1 + 3 },
      rendering.draw_line { color = c, width = 1, from = P, to = P, surface = surface, players = players })
  end
end

local function full_draw(player, st, slot, g, n)
  destroy_graph_objects(g)
  local o = graph_origin(player.index, slot)
  local surface = graph_surface()
  local players = { player }
  local qh = math.floor(n / GROUP)
  g.base = qh - (POINTS - 1)
  g.own_k, g.own_off = 1, 0
  compute_vals(st, g, qh - POINTS + 1, qh, n)

  local raw = window_max(g, qh)
  if g.ceil and g.ceil > raw then raw = g.ceil / 1.12 end   -- a ceiling line (capacity) stays inside
  local steps = 6
  local step = nice_step(raw * 1.25 / (g.signed and steps / 2 or steps))
  local count = math.max(1, math.ceil(raw * 1.25 / step))
  g.ymax = step * count
  g.ymin = nil
  if g.range and raw > 0 then
    -- strips: fit the axis to what's in the window, so a slow drift on a big total shows
    local mn = PL.window_min(g, qh)
    local span = math.max(raw - mn, raw * 0.04, 4)
    local rsteps = g.h and 3 or 5
    step = nice_step(span * 1.3 / rsteps)
    local ymin = math.max(0, math.floor((mn - span * 0.15) / step) * step)
    count = math.max(1, math.ceil((raw + span * 0.15 - ymin) / step))
    g.ymin, g.ymax = ymin, ymin + count * step
  end
  g.yfull = g.ymax
  g.bands, g.fitted = nil, nil
  local z = g.zoom or 1
  if (g.afit or z > 1) and not g.range and not g.yfix then
    -- zooming in keeps the lines in the middle of the view and follows them (the picked
    -- lines when chips are picked, else all of them); ↑ / ↓ move from there. Picked lines
    -- also get dotted lines where they go on this scale.
    local mn, mx
    if g.afit then mn, mx = KIND.fit_minmax(g, qh) end
    if mn then g.bands = { mn, mx } elseif z > 1 then mn, mx = KIND.fit_minmax(g, qh, true) end
    if mn then
      if z > 1 and raw > 0 then
        local r2 = raw / z
        local s2 = nice_step(r2 * 1.25 / (g.signed and steps / 2 or steps))
        local c2 = math.max(1, math.ceil(r2 * 1.25 / s2))
        local hgt = c2 * s2
        local mid = (mn + mx) / 2
        local base = math.floor((mid - hgt / 2) / s2 + 0.5) * s2
        -- zoomed with the wheel: the value that was under the cursor stays where the cursor is
        local an = g.anchor
        if an and an.v then
          local q = s2 / 4   -- a quarter grid step: close to the cursor, labels still round
          base = math.floor((an.v - an.f * hgt) / q + 0.5) * q
        end
        local ymin = base + (g.pan or 0) * s2
        -- ↑ / ↓ stop at the edges of the full graph (extra presses don't pile up)
        local top = math.max(g.yfull or g.ymax, mx)
        local bottom = (g.signed and math.min(-(g.yfull or g.ymax), mn)) or math.min(0, mn)
        if ymin + hgt > top then ymin = math.ceil((top - hgt) / s2) * s2 end
        if ymin < bottom then ymin = math.floor(bottom / s2) * s2 end
        if g.pan then g.pan = math.floor((ymin - base) / s2 + 0.5) end
        g.ymin, g.ymax = ymin, ymin + hgt
        g.fitted = { g.ymin, g.ymax }
        step, count = s2, c2
      end
    end
  end
  if z > 1 and not g.range and not g.yfix and not g.fitted and raw > 0 then
    -- zoomed in: the axis covers 1/z of the data; lines past it are cut flat at the edge
    local r2 = raw / z
    step = nice_step(r2 * 1.25 / (g.signed and steps / 2 or steps))
    count = math.max(1, math.ceil(r2 * 1.25 / step))
    g.ymax = step * count
    -- panned (whole grid steps): the window moves up or down, kept over the data
    local pan = g.pan or 0
    if pan ~= 0 then
      local full = math.ceil((g.yfull or g.ymax) / step)
      if g.signed then
        pan = math.max(-(full - count), math.min(full - count, pan))
        if pan ~= 0 then g.ymin, g.ymax = (pan - count) * step, (pan + count) * step; count = 2 * count end
      else
        pan = math.max(0, math.min(math.max(0, full - count), pan))
        if pan ~= 0 then g.ymin, g.ymax = pan * step, (pan + count) * step end
      end
      g.pan = pan
    end
  end
  if g.yfix then
    -- a fixed axis (0..100%)
    step, count = g.yfix / 4, 4
    g.ymin, g.ymax, g.yfull = nil, g.yfix, nil
  end
  -- a line on its own scale (no axis): fit its window to 80% of the height
  local own = window_max(g, qh, true)
  if own > 0 then
    local lo = g.ymin or 0
    g.own_k = (g.ymax - lo) * 0.8 / own
    g.own_off = lo
    compute_vals(st, g, qh - POINTS + 1, qh, n)
  end

  local x0, x1 = gml(g), g.w - KIND.gmr(g)
  local y0, y1 = M_TOP, gh(g) - gmb(g)
  local function static(t, a, b, obj) g.statics[#g.statics + 1] = { t = t, a = a, b = b, obj = obj } end
  local P = { 0, 0 }

  -- Background as a sprite on a low layer: shapes (lines, rectangles) always draw
  -- above sprites, so a rectangle here would hide the line-end icons.
  static("text", { g.w / 2, gh(g) / 2 }, nil,
    rendering.draw_sprite { sprite = "pp-white", tint = CLR.GRAPH_BG, target = P, render_layer = "floor",
      x_scale = g.w / 8, y_scale = gh(g) / 8, surface = surface, players = players })

  local lo = (g.signed and not g.ymin) and -count or 0
  if g.signed and g.labels then
    -- surplus above zero (green), deficit below (red)
    local yz = ypx(g, 0)
    static("rect", { x0, y0 }, { x1, yz },
      rendering.draw_rectangle { color = { r = 0.02, g = 0.07, b = 0.03, a = 0.35 }, filled = true, left_top = P, right_bottom = P, surface = surface, players = players })
    static("rect", { x0, yz }, { x1, y1 },
      rendering.draw_rectangle { color = { r = 0.08, g = 0.02, b = 0.02, a = 0.35 }, filled = true, left_top = P, right_bottom = P, surface = surface, players = players })
  end
  for i = lo, count do
    local v = (g.ymin or 0) + i * step
    local y = ypx(g, v)
    static("line", { x0, y }, { x1, y },
      rendering.draw_line { color = (g.signed and math.abs(v) < step * 0.01) and CLR.ZERO or CLR.GRID, width = (g.signed and math.abs(v) < step * 0.01) and 2 or 1, from = P, to = P, surface = surface, players = players })
    static("text", { x0 - 4, y }, nil,
      rendering.draw_text { text = g.unit == "W" and fmt_power(v)
        or (((g.range or g.fitted) and step < 1000 and math.abs(v) >= 1000) and ((v < 0 and "-" or "") .. (commas(math.floor(math.abs(v) + 0.5)):gsub("%.%d$", ""))))   -- fitted: "1,550" not two "1.6k"
        or (axis_label(v) .. (g.unit == "%" and "%" or (g.rate and "/m" or ""))), color = CLR.LABEL, target = P, alignment = "right", vertical_alignment = "middle", scale = 0.8, surface = surface, players = players })
  end

  for _, sv in ipairs(g.stages or {}) do
    if sv.v > 0 and sv.v <= g.ymax then
      local y = ypx(g, sv.v)
      local args = { color = CLR.STAGE, width = 1, from = P, to = P, surface = surface, players = players, dash_length = 6, gap_length = 5 }
      local ok, line = pcall(rendering.draw_line, args)
      if not ok then args.dash_length, args.gap_length = nil, nil; line = rendering.draw_line(args) end
      static("line", { x0, y }, { x1, y }, line)
      static("text", { x0 + 6, y - 2 }, nil,
        rendering.draw_text { text = sv.label, color = CLR.STAGE, target = P, alignment = "left", vertical_alignment = "bottom", scale = 0.7, surface = surface, players = players })
    end
  end

  local scale = SCALE_BY_KEY[graph_key(st)]
  local axis = scale.axis or 1000
  for i = 0, 10 do
    local x = x0 + (x1 - x0) * i / 10
    static("line", { x, y0 }, { x, y1 },
      rendering.draw_line { color = CLR.GRID, width = 1, from = P, to = P, surface = surface, players = players })
    if not g.no_x then
      local t = axis * (1 - i / 10)
      local txt = (t == math.floor(t)) and string.format("%d", t) or string.format("%.1f", t)
      static("text", { x, y1 + 4 }, nil,
        rendering.draw_text { text = txt, color = CLR.LABEL, target = P, alignment = "center", vertical_alignment = "top", scale = 0.8, surface = surface, players = players })
    end
  end

  if g.bands then KIND.draw_bands(g, static, x0, x1, y1, surface, players) end

  for si in ipairs(g.descs) do
    g.segs[si] = {}
    for q = qh - POINTS + 2, qh do draw_segment(g, o, si, q, surface, players) end
  end
  create_icons(st, g, surface, players)
  layout_icons(g, o, qh)
  if g.attacks then PL.draw_marks(st, g, o, qh, surface, players) end
  if g.brownout then PL.pw_brownout(g, o, qh, surface, players) end
  g.head = n
  g.qhead = qh
  g.dirty = false
  place_statics(g, o, now_q(st))
end

local function incremental_draw(player, st, slot, g, n)
  local qh = math.floor(n / GROUP)
  if qh - g.base > 3000 then return full_draw(player, st, slot, g, n) end
  local o = graph_origin(player.index, slot)
  -- the point for the previous head's group may have changed too
  local start = math.max(g.qhead, qh - POINTS + 1)
  compute_vals(st, g, start, qh, n)

  -- growth: only the new values can push past the axis; shrink: full scan every 15th update
  local grew = false
  for si, desc in ipairs(g.descs) do
    local vals = g.vals[si]
    if vals then
      local lim = desc.own and g.ymax * 0.98 or (g.yfull or g.ymax)
      local ft = g.fitted
      for q = start, qh do
        local v = vals[q]
        if v then
          if ft then
            if KIND.fit_follows(g, desc) and (v > ft[2] or v < ft[1]) then grew = true end
          elseif math.abs(v) > lim or (g.range and g.ymin and v < g.ymin) then
            grew = true
          end
        end
      end
    end
  end
  if grew then return full_draw(player, st, slot, g, n) end
  g.upd = (g.upd or 0) + 1
  if g.upd % 15 == 0 and (g.range or g.fitted or window_max(g, qh) < (g.yfull or g.ymax) * 0.25) then return full_draw(player, st, slot, g, n) end

  local surface = graph_surface()
  local players = { player }
  local first_visible = qh - POINTS + 2
  for si in ipairs(g.descs) do
    local segs, vals = g.segs[si], g.vals[si]
    for q = g.qhead - POINTS - 1, first_visible - 1 do
      local obj = segs[q]
      if obj then
        if obj.valid then obj.destroy() end
        segs[q] = nil
      end
      if q < first_visible - 1 then vals[q] = nil end
    end
    for q = math.max(start, first_visible), qh do
      local obj = segs[q]
      local a, b = vals[q - 1], vals[q]
      if obj and obj.valid and a and b then
        -- move the existing segment instead of recreating it
        obj.from = { world_x(g, o, q - 1), o.y + ypx(g, a) * PX }
        obj.to = { world_x(g, o, q), o.y + ypx(g, b) * PX }
        if g.descs[si].signcolor then obj.color = PL.sign_color(a, b) end
      else
        if obj and obj.valid then obj.destroy() end
        segs[q] = nil
        draw_segment(g, o, si, q, surface, players)
      end
    end
  end
  layout_icons(g, o, qh)
  if g.attacks then PL.draw_marks(st, g, o, qh, surface, players) end
  if g.brownout then PL.pw_brownout(g, o, qh, surface, players, start) end
  g.head = n
  g.qhead = qh
end

-- Restyle every existing segment after a hover change.
local function apply_hover(st, key)
  st.hover = key
  for _, g in pairs(st.graphs) do
    if g.hover ~= key then
      g.hover = key
      for si, segs in pairs(g.segs or {}) do
        local color, width = seg_style(g, si)
        local d0 = g.descs[si]
        if d0 and d0.pl then segs = {} end   -- totals don't react to row hover (and keep their sign colours)
        for _, obj in pairs(segs) do
          if obj.valid then
            obj.color = color
            obj.width = width
          end
        end
        local ic = g.icons and g.icons[si]
        if ic and ic.objs.lead.valid then ic.objs.lead.color = color end
      end
    end
  end
end

-- Called every tick for open windows: pans every 2 ticks, reads/draws on new samples.
-- New series load their 300-sample history a few per tick to avoid spikes.
local FULL_READS_PER_TICK = 1

local function needs_full_read(st, desc, n)
  if desc.custom then return false end
  local b = buffers(st)[desc.bkey]
  return not (b and b.head) or n - b.head >= SAMPLES - 2
end

local function graph_tick(player, st, force)
  if force == "open" then
    -- the list just did its full read this tick: draw empty graphs, load history from the next tick
    for _, g in pairs(st.graphs) do g.dirty = true end
    return
  end
  local n = math.floor(game.tick / tps(st))
  local any_dirty = false
  for _, g in pairs(st.graphs) do if g.dirty then any_dirty = true end end

  if force or any_dirty or st.graph_n ~= n then
    st.graph_n = n
    local stats = stats_list(player, st)
    local done, budget = {}, FULL_READS_PER_TICK
    for _, g in pairs(st.graphs) do
      for _, desc in ipairs(g.descs) do
        if not done[desc.bkey] then
          local full = needs_full_read(st, desc, n)
          if not full or budget > 0 then
            if full then budget = budget - 1 end
            read_buffer(st, stats, desc, n)
            done[desc.bkey] = true
          end
        end
      end
    end
    for slot, g in pairs(st.graphs) do
      if g.cam and g.cam.valid then
        local ready = true
        for _, desc in ipairs(g.descs) do
          if not done[desc.bkey] then ready = false break end
        end
        if ready then
          if g.dirty or not g.head or n < g.head then
            full_draw(player, st, slot, g, n)
          elseif n > g.head then
            incremental_draw(player, st, slot, g, n)
          end
        end
      end
    end
  end

  -- glide: move only when the graph has shifted by about a pixel
  local nq
  for slot, g in pairs(st.graphs) do
    if g.base and g.cam and g.cam.valid then
      if not g.pan_every then
        local ticks_per_point = tps(st) * GROUP
        g.pan_every = math.max(2, math.min(120, math.floor(ticks_per_point / gdx(g))))
      end
      if force or (game.tick + slot) % g.pan_every == 0 or (g.xh and g.xh.fresh) then
        nq = nq or now_q(st)
        place_statics(g, graph_origin(player.index, slot), nq)
      end
    end
  end
end

-- Set which rows a graph shows; marks it for a redraw if that changed.
local function set_series(st, slot, panel, rows_graphed)
  local g = st.graphs[slot]
  if not g then return end
  if st.kind == "pollution" and panel == "net" then return PL.descs(st, g) end
  local descs, parts = {}, {}
  local fresh = st.kind == "spoilage" and panel == "consumption"
  local waste = st.kind == "spoilage" and panel == "net"
  for i, r in ipairs(rows_graphed) do
    local bkey = r.merged and (r.name .. "|merged") or r.key
    if fresh then bkey = "fr|" .. bkey end
    descs[i] = { bkey = bkey, key = r.key, name = r.name, quality = r.quality, merged = r.merged,
      spf = fresh or nil, custom = fresh or nil, field = fresh and 1 or nil, waste = waste or nil,
      color = LINE_COLORS[KIND.color_slot(st, r.key)] }
    parts[i] = bkey
  end
  local sig = table.concat(parts, ",")
  if sig ~= g.sig then
    g.descs, g.sig, g.dirty, g.panel = descs, sig, true, panel
    g.hover = st.hover
  end
end

---------------------------------------------------------------------------
-- GUI building blocks
---------------------------------------------------------------------------

local HOT_ROWS = 20        -- rows per panel refreshed every LIST_INTERVAL
local LIST_INTERVAL = 10   -- ticks between hot-row refreshes
local FULL_INTERVAL = 60   -- ticks between full refreshes (re-sort, all rows)

local WINDOW_MODES = { "plus", "vanilla", "plus-only" }

-- Settings from the strip are stored in hidden per-player mod settings, so they
-- follow the player across saves. storage is only a fallback if a write fails.
local function read_setting(player, name)
  local ok, v = pcall(function() return player.mod_settings[name].value end)
  if ok then return v end
end

local function write_setting(player, name, value)
  return pcall(function() player.mod_settings[name] = { value = value } end)
end

local function window_mode(player)
  local st = get_state(player.index)
  local m = st.window_mode or read_setting(player, "pp-window-mode")
  if m ~= "vanilla" and m ~= "plus-only" then m = "plus" end
  return m
end

local function set_window_mode(player, st, m)
  st.window_mode = (not write_setting(player, "pp-window-mode", m)) and m or nil
end

-- Graph scale: starts at 100%, adjusted in 5% steps, remembered per player.
local GS = { MIN = 50, MAX = 300, STEP = 5, DEF = 65 }

local function graph_scale(player, st)
  local v = st.gscale or read_setting(player, "pp-graph-scale")
  if type(v) ~= "number" then v = GS.DEF end
  v = math.floor(v / GS.STEP + 0.5) * GS.STEP
  return math.max(GS.MIN, math.min(GS.MAX, v))
end

local function set_graph_scale(player, st, v)
  st.gscale = (not write_setting(player, "pp-graph-scale", v)) and v or nil
end

local function camera_zoom(player, st)
  return graph_scale(player, st) / 100
end

local function ui_scale(player)
  local ok, z = pcall(function() return player.display_scale end)
  return (ok and type(z) == "number" and z > 0) and z or 1
end

CLR.FIT = { 1, 0.85, 0.2 }
CLR.STAGE = { 0.85, 0.55, 0.35, 0.8 }
CLR.STAGES = { { 0.45, 0.75, 0.35 }, { 0.9, 0.8, 0.3 }, { 0.95, 0.55, 0.25 }, { 0.9, 0.3, 0.3 }, { 0.7, 0.4, 0.9 }, { 0.5, 0.6, 1 } }

local function add_fit(player, g)
  if (g.fit and g.fit.valid) or not (g.cam and g.cam.valid) then return end
  local p = g.cam.position
  local px, py = p.x or p[1], p.y or p[2]
  local hw, hh = g.w * PX / 2, gh(g) * PX / 2
  g.fit = rendering.draw_rectangle {
    color = CLR.FIT, width = 2, filled = false,
    left_top = { px - hw + PX, py - hh + PX }, right_bottom = { px + hw - PX, py + hh - PX },
    surface = GRAPH_SURFACE, players = { player },
  }
end

local function set_fit(player, st, on)
  for _, g in pairs(st.graphs or {}) do
    if on then
      add_fit(player, g)
    elseif g.fit then
      if g.fit.valid then g.fit.destroy() end
      g.fit = nil
    end
  end
end

local function toggle_button(parent, caption, tags, on, tooltip)
  local b = parent.add { type = "button", caption = caption, tags = tags, tooltip = tooltip }
  b.toggled = on
  b.style.minimal_width = 0
  return b
end

local function reset_sprite()
  if helpers.is_valid_sprite_path("utility/reset") then return "utility/reset" end
  return "utility/refresh"
end

local function quality_dropdown(parent, st, panel)
  if st.kind ~= "items" then return end
  local items = { { "production-plus.quality-separate" }, { "production-plus.quality-merged" } }
  local values = { "separate", "merged" }
  local sel = 1
  for name, q in pairs(prototypes.quality) do
    if not q.hidden then
      items[#items + 1] = { "", "[quality=" .. name .. "] ", q.localised_name }
      values[#values + 1] = name
    end
  end
  for i, v in ipairs(values) do if v == st.panels[panel].quality then sel = i end end
  parent.add { type = "drop-down", items = items, selected_index = sel, tags = { pp = "quality", panel = panel, values = values } }
end

local function icon_toggle(parent, sprite, tags, on, tooltip)
  local b = parent.add { type = "sprite-button", style = "tool_button", sprite = sprite, tags = tags, tooltip = tooltip }
  b.toggled = on
  return b
end

local function panel_header(parent, st, panel, title, no_flip)
  local p = st.panels[panel]
  local h = parent.add { type = "flow", direction = "horizontal" }
  h.style.vertical_align = "center"
  h.style.horizontal_spacing = 8
  h.style.padding = { 4, 8, 4, 12 }
  local tl = h.add { type = "label", caption = title, style = "caption_label",
    tooltip = { "production-plus.gt-" .. (st.kind or "items") .. "-" .. panel } }
  local push = h.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  KIND.zoom_buttons(h, st, KIND.zkey(st, panel, nil, true), false)
  icon_toggle(h, p.locked and "pp-lock" or "pp-unlock", { pp = "lock", panel = panel }, p.locked, { "production-plus.lock-tooltip" })
  if not no_flip then
    icon_toggle(h, "pp-flip", { pp = "flip", panel = panel }, p.flipped, { "production-plus.flip-tooltip" })
  end
  quality_dropdown(h, st, panel)
  h.add {
    type = "sprite-button", style = "tool_button_red", sprite = reset_sprite(),
    tooltip = { "production-plus.reset-tooltip" }, tags = { pp = "reset", panel = panel },
  }
end

-- Graph zoom (+ / −): steps, and graphs that don't get it (fixed or fitted axes).
KIND.ZOOMS = { 1, 1.5, 2, 3, 4, 6, 8, 12, 16, 24, 32, 48, 64, 128 }
KIND.NO_ZOOM = { evolution = true, pwres = true }
function KIND.zkey(st, panel, slot, header)
  if header then return (st.kind or "items") .. "|c|" .. panel end
  return (st.kind or "items") .. "|" .. tostring(st.view) .. "|" .. tostring(slot) .. "|" .. panel
end
function KIND.zcap(z) return (z == math.floor(z) and string.format("%d×", z) or string.format("%.1f×", z)) end
function KIND.zoom_buttons(parent, st, zk, side, short)
  -- zoom is the mouse wheel (and keys); the button lets go of the lines selected on the graph
  st.gzoom = st.gzoom or {}
  local z = st.gzoom[zk] or 1
  local fl = parent.add { type = "flow", direction = side and "vertical" or "horizontal" }
  if not side then fl.style.vertical_align = "center" end
  if side then fl.style.horizontal_align = "center"; fl.style.width = 26; fl.style.top_padding = 4 end
  local sz = side and 24 or 28
  local rs = fl.add { type = "sprite-button", style = side and "mini_button" or "tool_button",
    sprite = helpers.is_valid_sprite_path("utility/reset") and "utility/reset" or "utility/refresh",
    tags = { pp = "gzreset", zk = zk }, tooltip = { "production-plus.gz-reset" } }
  rs.style.width, rs.style.height = sz, sz
  rs.style.padding = side and 2 or 4
  rs.enabled = false   -- lit by refresh while lines are selected
  st.gz_rs = st.gz_rs or {}
  st.gz_rs[zk] = rs
end

-- The (i) after the line slots under a graph: how zoom and the slots work.
function KIND.zoom_help(fl, key)
  local ic = KIND.info_img()
  if not ic then return end
  local i = fl.add { type = "sprite", sprite = ic, tooltip = { "production-plus." .. (key or "gz-help") } }
  i.style.size = 16
  i.style.stretch_image_to_widget_size = true
  i.style.left_margin = 4
  i.style.top_margin = 4
end

-- Wheel over a graph: zoom in / out toward the cursor (Shift: move up / down). Returns true when a
-- graph took it.
KIND.BANDS = 10
function KIND.graph_wheel(e, d, pan)
  local player = game.get_player(e.player_index)
  local st = player and get_state(e.player_index)
  local zk = st and st.ghover
  if not zk then return false end
  local g
  for _, x in pairs(KIND.all_graphs(st)) do if x.zkey == zk and x.cam and x.cam.valid then g = x end end
  if not g then st.ghover = nil return false end
  if pan then
    KIND.pan_click(player, st, zk, d, false)
  else
    local z = st.gzoom and st.gzoom[zk] or 1
    if d < 0 and z <= 1 then return true end
    -- the value under the cursor, from the strip it's in (top strip = 1)
    local anchor
    local h = g.xh
    local dot = h and not h.hidden and h.sy and h.dot and h.dot.valid and h.sy
    if (dot or st.gbandf) and g.ymax then
      local H = gh(g)
      -- toward the crosshair's dot (the line under the cursor), else the cursor's height
      local ypix = dot or st.gbandf * H
      local y0, y1 = M_TOP, H - gmb(g)
      local f = math.max(0, math.min(1, (y1 - ypix) / (y1 - y0)))
      local lo = g.ymin or (g.signed and -g.ymax or 0)
      anchor = { v = lo + f * (g.ymax - lo), f = f }
    end
    KIND.zoom_click(player, st, zk, d, false, anchor)
    if (st.gzoom and st.gzoom[zk] or 1) <= 1 then KIND.zoom_click(player, st, zk, -1, true) end
  end
  if player.gui.screen[WINDOW] then graph_tick(player, st, true) end
  return true
end

-- A click on a zoomed graph: the spot clicked (its strip) moves to the middle of the view.
function KIND.graph_centre(player, st, zk, band)
  local z = st.gzoom and st.gzoom[zk] or 1
  if z <= 1 then return end
  local g
  for _, x in pairs(KIND.all_graphs(st)) do if x.zkey == zk and x.cam and x.cam.valid then g = x end end
  if not (g and g.ymax) then return end
  local H = gh(g)
  local ypix = band * H   -- band: 0..1 from the top
  local y0, y1 = M_TOP, H - gmb(g)
  local f = math.max(0, math.min(1, (y1 - ypix) / (y1 - y0)))
  local lo = g.ymin or (g.signed and -g.ymax or 0)
  local anchor = { v = lo + f * (g.ymax - lo), f = 0.5 }
  st.ganchor = st.ganchor or {}
  st.ganchor[zk] = anchor
  if st.gpan then st.gpan[zk] = nil end
  for _, x in pairs(KIND.all_graphs(st)) do
    if x.zkey == zk then x.anchor, x.pan, x.dirty = anchor, nil, true end
  end
  if player.gui.screen[WINDOW] then graph_tick(player, st, true) end
end

-- The window's graphs plus the electric network window's.
function KIND.all_graphs(st)
  local ns = st.nw and st.nw.ns
  if not ns then return st.graphs or {} end
  local out = {}
  for k, g in pairs(st.graphs or {}) do out["m" .. tostring(k)] = g end
  for k, g in pairs(ns.graphs or {}) do out["n" .. tostring(k)] = g end
  return out
end

-- A graph's auto-fit changed: the fitted view starts at 1× with no pan (zoom is set again by hand).
function KIND.set_fit(st, g, fit, sig)
  g.afit, g.afit_sig, g.dirty, g.pan = fit, sig, true, nil
  if g.zkey and st.gpan then st.gpan[g.zkey] = nil end
end
-- The zoom label: "fit" on a fitted graph at 1×.
function KIND.zlabel(st, zk)
  local l = zk and st.gz_lbl and st.gz_lbl[zk]
  if not (l and l.valid) then return end
  local z = st.gzoom and st.gzoom[zk] or 1
  l.caption = KIND.zcap(z)
  l.style.font_color = z > 1 and { 1, 0.85, 0.4 } or CLR.LABEL
end

-- ↑ / ↓ clicked: move the zoomed window a grid step (Shift: five).
function KIND.pan_click(player, st, zk, d, shift)
  st.gpan = st.gpan or {}
  local base = st.gpan[zk] or 0
  for _, g in pairs(KIND.all_graphs(st)) do if g.zkey == zk then base = g.pan or 0 end end   -- as the graph kept it (clamped)
  local p = base + d * (shift and 5 or 1)
  for _, g in pairs(KIND.all_graphs(st)) do
    if g.zkey == zk then g.pan, g.dirty = p, true end
  end
  st.gpan[zk] = p ~= 0 and p or nil
end

-- + / − clicked: step the zoom (Shift: all the way), redraw every graph with that key.
function KIND.zoom_click(player, st, zk, d, shift, anchor)
  st.ganchor = st.ganchor or {}
  st.ganchor[zk] = anchor
  for _, g in pairs(KIND.all_graphs(st)) do if g.zkey == zk then g.anchor = anchor end end
  st.gzoom = st.gzoom or {}
  local cur = st.gzoom[zk] or 1
  local i = 1
  for k, z in ipairs(KIND.ZOOMS) do if z == cur then i = k end end
  if shift then i = d > 0 and #KIND.ZOOMS or 1 else i = math.max(1, math.min(#KIND.ZOOMS, i + d)) end
  local z = KIND.ZOOMS[i]
  st.gzoom[zk] = z > 1 and z or nil
  st.gpan = st.gpan or {}
  if z == 1 then st.gpan[zk] = nil end
  for _, g in pairs(KIND.all_graphs(st)) do
    if g.zkey == zk then g.zoom, g.dirty = z, true; if z == 1 then g.pan = nil end end
  end
  for _, b in ipairs(st.gz_pan and st.gz_pan[zk] or {}) do if b.valid then b.visible = z > 1 end end
  KIND.zlabel(st, zk)
end

local function add_camera(parent, player, st, slot, panel, width, height, mb, header)
  width = width or GRAPH_W
  height = height or GRAPH_H
  local zoomable = not KIND.NO_ZOOM[panel] and not panel:find("^pl%-") and height >= 100
  local zk = zoomable and KIND.zkey(st, panel, slot, header)
  if zoomable and not header then
    -- + / − beside the graph
    local holder = parent.add { type = "flow", direction = "horizontal" }
    holder.style.horizontal_spacing = 2
    parent = holder
    width = width - 28   -- the buttons go on its right (added after the camera)
  end
  local o = graph_origin(player.index, slot)
  local old = st.graphs[slot]
  if old and old.fit and old.fit.valid then old.fit.destroy() end
  if old then KIND.xh_kill(old); KIND.pins_kill(old) end
  local cam = parent.add {
    type = "camera", name = "pp_cam_" .. slot,
    position = { o.x + width * PX / 2, o.y + height * PX / 2 },
    surface_index = graph_surface().index,
    zoom = camera_zoom(player, st),
  }
  cam.style.width = width
  cam.style.height = height
  -- every graph gets the crosshair (and pins); only zoomable ones zoom
  local xk = zk or ("x|" .. tostring(st.view) .. "|" .. panel .. "|" .. tostring(slot) .. (header and "|h" or ""))
  if xk then
    local zk = xk
    pcall(function() cam.raise_hover_events = true end)
    cam.tags = { pp = "gcam", zk = zk }
    -- invisible columns over the graph: the game only says the mouse is over an element, not
    -- where. A column says the time; the one under the mouse splits into KIND.BANDS cells,
    -- which say the height too (crosshair, wheel zoom toward the cursor, click to centre).
    pcall(function()
      local fl = cam.add { type = "flow", direction = "horizontal" }
      fl.style.horizontal_spacing = 0
      local cw = KIND.XCOL
      local n = math.max(1, math.floor(width / cw))
      for c = 1, n do
        local w = (c == n) and (width - cw * (n - 1)) or cw
        local b = fl.add { type = "empty-widget", raise_hover_events = true, tags = { pp = "gcol", zk = zk, c = c, w = w, h = height } }
        b.style.width = w
        b.style.height = height
      end
    end)
  end
  st.graphs[slot] = { cam = cam, w = width, panel = panel, signed = (panel == "net"), descs = {}, dirty = true,
    statics = {}, segs = {}, vals = {}, h = (height ~= GRAPH_H) and height or nil, mb = mb,
    zkey = zk or nil, zoom = zk and st.gzoom and st.gzoom[zk] or nil, pan = zk and st.gpan and st.gpan[zk] or nil,
    anchor = zk and st.ganchor and st.ganchor[zk] or nil, mark = st.gmark and st.gmark[xk] or nil, xkey = xk,
    pin_pi = player.index, pin_tq = tps(st) * GROUP, skind = st.kind }
  KIND.set_sel(st.graphs[slot], KIND.gsel(st, panel))
  if zk and not header then KIND.zoom_buttons(parent, st, zk, true, height < 132) end
  if st.settings_open then add_fit(player, st.graphs[slot]) end
  return cam
end

---------------------------------------------------------------------------
-- Cells. Each cell keeps a shadow of what it shows; writes happen only on change.
---------------------------------------------------------------------------

-- Common: icon identity (only when the row's item changes).
local function set_identity(sh, b, st, r, panel)
  if sh.key == r.key then return end
  sh.key = r.key
  b.sprite = KIND.sprite(st.kind, r.name)
  b.quality = (r.quality and r.quality ~= "normal") and r.quality or nil
  b.tooltip = { "production-plus.cell-tooltip", display_name(st, r) }
  b.tags = { pp = "pick", panel = panel, key = r.key }
end

local function set_caption(sh, field, el, text)
  if sh[field] ~= text then sh[field] = text; el.caption = text end
end

local function set_font(sh, field, el, color, ci)
  if sh[field] ~= ci then sh[field] = ci; el.style.font_color = color end
end

local function color_index(row)
  if math.abs(row.net) < 0.05 or (row.p > EPS and math.abs(row.net / row.p) < 0.0005) then return 0 end
  return row.net < 0 and 1 or 2
end

-- Columns view cell: [icon w/ total] [bar] [rate]
local function new_cell(t)
  local box = t.add { type = "frame", style = "pp_cell" }
  local cell = box.add { type = "flow", direction = "horizontal" }
  cell.style.width = ICN.CELL_W or 270
  cell.style.height = 48
  cell.style.vertical_align = "center"
  cell.style.horizontal_spacing = 8
  cell.style.left_padding = 4
  local b = cell.add { type = "sprite-button", style = "slot_button", raise_hover_events = true }
  local bar = cell.add { type = "progressbar", value = 0 }
  bar.style.width = math.max(40, (ICN.CELL_W or 270) - 160)
  bar.style.color = CLR.BAR_IDLE
  local l = cell.add { type = "label" }
  l.style.width = 90
  l.style.horizontal_align = "right"
  return { el = box, b = b, bar = bar, l = l }
end


local function set_selected(sh, sel)
  if sh.sel == sel then return end
  sh.sel = sel
  sh.el.style = sel and "pp_cell_selected" or (sh.base or "pp_cell")
  sh.fc, sh.tfc = nil, nil -- force text colours to be re-applied
end

local function fill_cell(sh, st, r, panel, max, color_by_key, totals, hl)
  local b, bar, l = sh.b, sh.bar, sh.l
  set_identity(sh, b, st, r, panel)
  local sel = hl[r.key] == true
  set_selected(sh, sel)
  if st.kind == "spoilage" and panel ~= "production" then
    local ns = short(r.pn)
    if sh.num ~= ns then sh.num = ns; b.number = r.pn end
    local ci = color_by_key[r.key] or 0
    if sh.bc ~= ci then sh.bc = ci; bar.style.color = ci > 0 and LINE_COLORS[ci] or CLR.BAR_IDLE end
    return GB.cell(sh, st, r, panel, hl, set_caption, set_font)
  end

  local v, count
  if panel == "production" then v, count = r.p, r.pn
  elseif panel == "consumption" then v, count = r.c, r.cn
  else v, count = r.net, r.nn end

  local ns = short(count)
  if sh.num ~= ns then sh.num = ns; b.number = count end

  local bv = max > 0 and math.min(math.abs(v) / max, 1) or 0
  bv = math.floor(bv * 200 + 0.5) / 200
  if sh.bv ~= bv then sh.bv = bv; bar.value = bv end

  local ci = color_by_key[r.key] or 0
  if sh.bc ~= ci then sh.bc = ci; bar.style.color = ci > 0 and LINE_COLORS[ci] or CLR.BAR_IDLE end

  local text
  if st.mode == "percent" then
    if panel == "production" then text = fmt_share(r.p, totals.p)
    elseif panel == "consumption" then text = fmt_share(r.c, totals.c)
    else text = fmt_net_percent(r) end
  else
    text = panel == "net" and fmt_net(r.net) or fmt_amount(v)
  end
  local est = panel ~= "consumption" and GB.est_row(st, r)
  if est then text = "~" .. text end
  if sh.est ~= est then sh.est = est; l.tooltip = est and { "production-plus.est-rot-tooltip" } or nil end
  set_caption(sh, "cap", l, text)
  if sel then
    set_font(sh, "fc", l, CLR.SELECTED_TEXT, -1)
  elseif panel == "net" then
    local nci = color_index(r)
    if st.kind == "pollution" and nci > 0 then nci = 3 - nci end   -- emitting is bad, absorbing is good
    set_font(sh, "fc", l, CLR.NET_COLORS[nci], nci)
  else
    set_font(sh, "fc", l, CLR.WHITE, 3)
  end
end

-- Table view row: [icon + name] [produced] [consumed] [net]
-- Table view geometry
-- Same footprint as the Columns view (3 x 556 px panels + 2 x 12 px gaps; header 36 + graph 200 + list 560).
local TG = {}   -- Table / Power view geometry (same footprint as the Columns view)
TG.TABLE_W, TG.TABLE_H = 1692, 796
TG.COL_NUM, TG.COL_PCT, TG.COL_BAR, TG.COL_GAP = 120, 90, 220, 12
TG.SCROLLBAR_W = 12
TG.ROW_LEFT_PAD, TG.ROW_RIGHT_PAD = 4, 14
-- table content width = pane width - pane padding (2 x 4) - scrollbar
TG.ROW_INNER_W = TG.TABLE_W - 8 - TG.SCROLLBAR_W - TG.ROW_LEFT_PAD - TG.ROW_RIGHT_PAD
TG.COL_TREND, TG.COL_HEAD = 70, 230
TG.COL_ITEM = TG.ROW_INNER_W - (TG.COL_NUM * 3 + TG.COL_BAR + TG.COL_TREND + TG.COL_HEAD) - 6 * TG.COL_GAP
TG.BAR_HALF = TG.COL_BAR / 2
TG.METER_ROOM = TG.BAR_HALF - 1   -- each side of the 2 px divider
-- table content width = pane width - pane padding (2 x 4) - scrollbar

KIND.TILES_H = 66
KIND.DET_W = 0.33   -- share of the window's width for the details panel
KIND.TILE_ST = { "short", "tight", "maxed", "piling" }

-- Table view: status of every row (counts and worst case for the tiles), then the rows to
-- show: idle ones only with "show idle", and only the picked status when a tile is on.
function KIND.t_filter(player, st, view, prows)
  local counts, worst, out = {}, {}, {}
  for _, r in ipairs(prows) do
    local s = KIND.status(r, CAP.lookup(player, st, r) or nil)
    counts[s] = (counts[s] or 0) + 1
    local w = worst[s]
    local score = (s == "short" and -r.net) or (s == "tight" and -(r.net / math.max(r.c, 1))) or (s == "piling" and r.net) or r.p
    if not w or score > w.score then worst[s] = { score = score, r = r } end
    if (s ~= "idle" or st.tidle) and (not st.tfilter or st.tfilter == s) then out[#out + 1] = r end
  end
  KIND.t_tiles(player, st, view, counts, worst)
  return out
end

function KIND.rich(kind, name)
  return (kind == "fluids" and "[fluid=" or "[item=") .. name .. "]"
end

function KIND.t_tiles(player, st, view, counts, worst)
  local el = view.tiles
  if not (el and el.valid) then return end
  local W = math.floor((TG.TABLE_W - 16 - 3 * 8) / 4)
  GB.put(view, "tiles", el, function(r)
    for _, s in ipairs(KIND.TILE_ST) do
      local on = st.tfilter == s
      local tg = { pp = "tfilter", s = s }
      local tip = { "", { "production-plus.tt-" .. s .. "-tooltip" }, "\n", { "production-plus.tt-click" } }
      local f = r.add { type = "frame", style = on and "pp_cell_selected" or "pp_cell", direction = "vertical", tags = tg, tooltip = tip }
      f.style.width = W
      f.style.height = KIND.TILES_H - 10
      f.style.padding = { 4, 10 }
      local h = f.add { type = "flow", direction = "horizontal", tags = tg, tooltip = tip }
      h.style.vertical_align = "center"
      h.style.horizontal_spacing = 8
      local l = h.add { type = "label", caption = { "production-plus.tt-" .. s }, tags = tg, tooltip = tip }
      l.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
      local n = counts[s] or 0
      local v = h.add { type = "label", caption = { "production-plus.tt-n", n }, tags = tg, tooltip = tip }
      v.style.font = "heading-2"
      v.style.font_color = on and CLR.SELECTED_TEXT or (n > 0 and KIND.ST_COLOR[s] or CLR.WHITE)
      local w = worst[s]
      local sub = f.add { type = "label", tags = tg, tooltip = tip,
        caption = w and { "", KIND.rich(st.kind, w.r.name), " ", display_name(st, w.r), "  ", (s == "maxed") and fmt_amount(w.r.p) or fmt_net(w.r.net) } or "" }
      sub.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
    end
  end)
end

-- Table view graph with nothing picked: the 5 worst shortages, as shortfall per minute.
function KIND.t_overview(st, slot, rows)
  local g = st.graphs[slot]
  if not g then return end
  if g.focus then g.focus, g.brownout, g.stages = nil, nil, nil end
  g.signed = false
  local list = {}
  for _, r in ipairs(rows) do if r.net < -0.05 then list[#list + 1] = r end end
  table.sort(list, function(a, b) return a.net < b.net end)
  local descs, parts = {}, {}
  for i = 1, math.min(5, #list) do
    local r = list[i]
    local bkey = r.merged and (r.name .. "|merged") or r.key
    descs[i] = { bkey = bkey, key = r.key, name = r.name, quality = r.quality, merged = r.merged, neg = true,
      color = LINE_COLORS[KIND.color_slot(st, r.key)] }
    parts[i] = bkey
  end
  local sig = "short|" .. table.concat(parts, ",")
  if g.sig ~= sig then g.descs, g.sig, g.dirty, g.panel = descs, sig, true, "net" end
end

-- Graph for the picked item: made (solid) against used (dashed), red where more is used than
-- made, capacity as a dashed line.
function KIND.t_focus(player, st, slot, r)
  local g = st.graphs[slot]
  if not g then return end
  g.focus, g.signed, g.brownout = true, false, true
  local cap = CAP.lookup(player, st, r)
  g.stages = (cap and cap.cap > 0) and { { v = cap.cap, label = { "production-plus.t-capacity", fmt_amount(cap.cap) } } } or nil
  local sig = "focus|" .. r.key
  if g.sig ~= sig then
    local bkey = r.merged and (r.name .. "|merged") or r.key
    g.descs = {
      { bkey = bkey, key = r.key .. "|p", name = r.name, quality = r.quality, merged = r.merged, field = 1, color = { r = 0.2, g = 0.55, b = 1 } },
      { bkey = bkey, key = r.key .. "|c", name = r.name, quality = r.quality, merged = r.merged, field = 2, color = { r = 1, g = 0.45, b = 0.15 }, dash = true },
    }
    g.sig, g.dirty = sig, true
  end
end

-- Details of the picked item: what makes it, what uses it (machines running now), what's in
-- storage, how long that lasts, headroom. The machine scan is redone every 10 s at most.
function KIND.t_scan(player, st, name)
  local kind = st.kind
  local typ = kind == "fluids" and "fluid" or "item"
  local out = { made = {}, used = {}, drills = 0, stock = 0, t = game.tick, key = st.tpick }
  for _, s in ipairs(CAP.surfaces(player, st)) do
    local ms = {}
    pcall(function() ms = s.find_entities_filtered { type = { "assembling-machine", "furnace", "rocket-silo" }, force = player.force } end)
    for _, e in ipairs(ms) do
      local ok, rec = pcall(function() return e.get_recipe() end)
      if ok and rec then
        local working = e.status == defines.entity_status.working
        for side, list in pairs({ out = out.made, ["in"] = out.used }) do
          local rate = GB.recipe_rate(e, rec, name, side, typ)
          if rate > 0 then
            local x = list[rec.name] or { n = 0, w = 0, rate = 0 }
            list[rec.name] = x
            x.n = x.n + 1
            if working then x.w, x.rate = x.w + 1, x.rate + rate end
          end
        end
      end
    end
    pcall(function()
      for _, d in ipairs(s.find_entities_filtered { type = "mining-drill", force = player.force }) do
        local t = d.mining_target
        local pr = t and t.valid and t.prototype.mineable_properties.products
        if pr then for _, x in ipairs(pr) do if x.name == name then out.drills = out.drills + 1 break end end end
      end
    end)
    if typ == "item" then
      pcall(function()
        for _, net in ipairs(player.force.logistic_networks[s.name] or {}) do out.stock = out.stock + net.get_item_count(name) end
      end)
    else
      pcall(function()
        for _, tk in ipairs(s.find_entities_filtered { type = "storage-tank", force = player.force }) do
          out.stock = out.stock + ((tk.get_fluid_contents() or {})[name] or 0)
        end
      end)
    end
  end
  return out
end

function KIND.t_details(player, st, view, by_key)
  local el = view.det
  if not (el and el.valid) then return end
  local key = st.tpick
  local r = key and (by_key[key] or zero_row(key, st.kind))
  if r and not (st.tdet and st.tdet.key == key and game.tick - st.tdet.t < 600) then st.tdet = KIND.t_scan(player, st, r.name) end
  local d = st.tdet
  local DW = math.floor(TG.TABLE_W * KIND.DET_W) - 16 - 16
  GB.put(view, "det", el, function(p)
    if not r then
      GB.caption(p, { "production-plus.t-det" })
      local l = p.add { type = "label", caption = { "production-plus.t-det-none" } }
      l.style.font_color = CLR.LABEL
      l.style.single_line = false
      l.style.maximal_width = DW
      return
    end
    local cap = CAP.lookup(player, st, r)
    local stat = KIND.status(r, cap or nil)
    -- header: name and status
    local h = p.add { type = "flow", direction = "horizontal" }
    h.style.vertical_align = "center"
    h.style.horizontal_spacing = 8
    h.add { type = "label", style = "caption_label", caption = { "", KIND.rich(st.kind, r.name), " ", display_name(st, r) },
      tooltip = { "production-plus.t-pedia-hint" } }
    local ch = h.add { type = "label", caption = { "production-plus.st-" .. stat }, tooltip = { "production-plus.st-" .. stat .. "-tooltip" } }
    ch.style.font = "default-small-semibold"
    ch.style.font_color = KIND.ST_COLOR[stat]
    -- three tiles: balance, in storage, lasts
    local tw = math.floor((DW - 2 * 6) / 3)
    local tr = p.add { type = "flow", direction = "horizontal" }
    tr.style.horizontal_spacing = 6
    tr.style.top_margin = 4
    local function tile(label, value, color, tip)
      local f = tr.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = tip }
      f.style.width = tw
      f.style.padding = { 2, 8 }
      local a = f.add { type = "label", caption = label, tooltip = tip }
      a.style.font_color = CLR.LABEL
      local b = f.add { type = "label", caption = value, tooltip = tip }
      b.style.font = "default-large-bold"
      if color then b.style.font_color = color end
    end
    local nci = color_index(r)
    tile({ "production-plus.tc-balance" }, fmt_net(r.net), CLR.NET_COLORS[nci], { "production-plus.tc-balance-tooltip" })
    tile({ st.kind == "fluids" and "production-plus.t-stock-fluid" or "production-plus.t-stock" }, short(d.stock), nil,
      { st.kind == "fluids" and "production-plus.t-stock-fluid-tooltip" or "production-plus.t-stock-tooltip" })
    local lasts, lcol = "—", nil
    if r.net < -0.05 then
      local mins = d.stock / -r.net
      lasts = d.stock > 0 and GB.fmt_dur(mins * 3600) or { "production-plus.t-empty" }
      lcol = mins < 30 and GB.STATE.bad or (mins < 120 and GB.STATE.warn or nil)
    end
    tile({ "production-plus.t-lasts-short" }, lasts, lcol, { "production-plus.t-lasts-tooltip" })
    -- made by / used by: one line per recipe, rate and share, machines under it
    local function top(list, n)
      local arr = {}
      for rn, x in pairs(list) do arr[#arr + 1] = { rn = rn, x = x } end
      table.sort(arr, function(a, b) return a.x.rate > b.x.rate end)
      local outl = {}
      for i = 1, math.min(n, #arr) do outl[i] = arr[i] end
      return outl
    end
    local NW = DW - 24 - 76 - 70 - 3 * 6
    local function section(title, list, total, color, empty)
      local sh = p.add { type = "label", caption = title }
      sh.style.font = "default-bold"
      sh.style.font_color = CLR.LABEL
      sh.style.top_margin = 6
      if #list == 0 and empty then
        local l = p.add { type = "label", caption = empty }
        l.style.font_color = CLR.LABEL
        return
      end
      local t = p.add { type = "table", column_count = 4 }
      t.style.horizontal_spacing = 6
      t.style.vertical_spacing = 0
      for _, m in ipairs(list) do
        local rp = prototypes.recipe[m.rn]
        local tip = { "production-plus.ag-recipe-tip", m.x.w, m.x.n }
        t.add { type = "sprite", sprite = "recipe/" .. m.rn, tooltip = tip }.style.size = 24
        local col = t.add { type = "flow", direction = "vertical", tooltip = tip }
        col.style.vertical_spacing = 0
        col.style.width = NW
        col.add { type = "label", caption = rp and rp.localised_name or m.rn, tooltip = tip }
        local sub = col.add { type = "label", caption = { "production-plus.t-machines", m.x.w, m.x.n }, tooltip = tip }
        sub.style.font = "default-small"
        sub.style.font_color = CLR.LABEL
        local v = t.add { type = "label", caption = fmt_amount(m.x.rate), tooltip = tip }
        v.style.width = 76
        v.style.horizontal_align = "right"
        local b = t.add { type = "progressbar", value = total > 0 and m.x.rate / total or 0, tooltip = tip }
        b.style.width = 70
        b.style.color = color
      end
    end
    local made, mt = top(d.made, 4), 0
    for _, m in pairs(d.made) do mt = mt + m.rate end
    local used, ut = top(d.used, 5), 0
    for _, m in pairs(d.used) do ut = ut + m.rate end
    section({ "production-plus.t-sec-made" }, made, mt, { 0.2, 0.55, 1 },
      d.drills > 0 and { "production-plus.t-drills", d.drills } or { "production-plus.t-made-none" })
    if d.drills > 0 and #made > 0 then
      local l = p.add { type = "label", caption = { "production-plus.t-drills", d.drills } }
      l.style.font_color = CLR.LABEL
    end
    section({ "production-plus.t-sec-used" }, used, ut, { 1, 0.45, 0.15 }, { "production-plus.t-used-none" })
  end)
end

-- Table view row: [icon swatch name] [produced] [consumed] [net] [net %] [deficit|surplus meter]
local function new_table_row(t)
  local box = t.add { type = "frame", style = "pp_row" }
  box.style.horizontally_stretchable = true
  local row = box.add { type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = TG.COL_GAP
  row.style.left_padding = TG.ROW_LEFT_PAD
  row.style.right_padding = TG.ROW_RIGHT_PAD
  row.style.height = 44
  row.style.horizontally_stretchable = true
  local cell = row.add { type = "flow", direction = "horizontal" }
  cell.style.vertical_align = "center"
  cell.style.horizontal_spacing = 8
  cell.style.width = TG.COL_ITEM
  local b = cell.add { type = "sprite-button", style = "slot_button", raise_hover_events = true }
  local sw = cell.add { type = "progressbar", value = 1 }
  sw.style.width = 12
  sw.style.height = 4
  sw.style.bar_width = 4
  sw.visible = false
  local name = cell.add { type = "label" }
  local chip = cell.add { type = "label" }
  chip.style.font = "default-small-semibold"
  local function num(w)
    local l = row.add { type = "label" }
    l.style.width = w
    l.style.horizontal_align = "right"
    return l
  end
  local l1, l2, l3 = num(TG.COL_NUM), num(TG.COL_NUM), num(TG.COL_NUM)
  -- balance bar: [track-left][red][divider][green][track-right], centred on zero
  local meter = row.add { type = "flow", direction = "horizontal" }
  meter.style.width = TG.COL_BAR
  meter.style.horizontal_spacing = 0
  meter.style.vertical_align = "center"
  local tl = meter.add { type = "frame", style = "pp_track_left" }
  tl.style.width = TG.METER_ROOM
  local red = meter.add { type = "frame", style = "pp_pill_red" }
  red.visible = false
  meter.add { type = "frame", style = "pp_bar_mid" }
  local green = meter.add { type = "frame", style = "pp_pill_green" }
  green.visible = false
  local tr = meter.add { type = "frame", style = "pp_track_right" }
  tr.style.width = TG.METER_ROOM
  local lt = num(TG.COL_TREND)
  lt.style.horizontal_align = "center"
  lt.style.font = "default-large-bold"
  local lh = num(TG.COL_HEAD)
  return { el = box, base = "pp_row", b = b, sw = sw, name = name, chip = chip, l1 = l1, l2 = l2, l3 = l3, lt = lt, lh = lh,
    tl = tl, tr = tr, red = red, green = green,
    all = { box, row, cell, sw, name, chip, l1, l2, l3, meter, tl, red, green, tr, lt, lh } }
end

local function fill_table_row(sh, st, r, max, color_by_key, totals, hl, player)
  local changed = sh.key ~= r.key
  set_identity(sh, sh.b, st, r, "net")
  if changed then
    sh.b.tooltip = { "production-plus.trow-tooltip", display_name(st, r) }
    -- the whole row picks, not only the icon
    for _, el in ipairs(sh.all or {}) do if el.valid then el.tags = { pp = "pick", panel = "net", key = r.key } end end
  end
  local sel = hl[r.key] == true
  if sh.sel ~= sel then sh.nc = nil; sh.stat = nil end
  set_selected(sh, sel)
  if changed then sh.name.caption = display_name(st, r) end

  local ns = short(r.nn)
  if sh.num ~= ns then sh.num = ns; sh.b.number = r.nn end

  local ci = color_by_key[r.key] or 0
  if sh.sc ~= ci then
    sh.sc = ci
    sh.sw.visible = ci > 0
    if ci > 0 then sh.sw.style.color = LINE_COLORS[ci] end
  end

  player = player or (st.pidx and game.get_player(st.pidx))
  local cap = player and CAP.lookup(player, st, r)
  local stat = KIND.status(r, cap)
  if sh.stat ~= stat then
    sh.stat = stat
    sh.chip.caption = { "production-plus.st-" .. stat }
    sh.chip.tooltip = { "production-plus.st-" .. stat .. "-tooltip" }
    sh.chip.style.font_color = sel and CLR.SELECTED_TEXT or KIND.ST_COLOR[stat]
  end

  if sh.nc ~= sel then
    sh.nc = sel
    local tc = sel and CLR.SELECTED_TEXT or CLR.WHITE
    sh.name.style.font_color = tc
    sh.l1.style.font_color = tc
    sh.l2.style.font_color = tc
    sh.lh.style.font_color = tc
  end

  local est = GB.est_row(st, r)
  if st.mode == "percent" then
    set_caption(sh, "c1", sh.l1, fmt_share(r.p, totals.p))
    set_caption(sh, "c2", sh.l2, fmt_share(r.c, totals.c))
  else
    set_caption(sh, "c1", sh.l1, (est and "~" or "") .. fmt_amount(r.p))
    set_caption(sh, "c2", sh.l2, fmt_amount(r.c))
  end
  if sh.est ~= est then
    sh.est = est
    sh.l1.tooltip = est and { "production-plus.est-rot-tooltip" } or nil
    sh.l3.tooltip = est and { "production-plus.est-rot-tooltip" } or nil
  end
  set_caption(sh, "c3", sh.l3, (est and "~" or "") .. fmt_net(r.net))
  if sel then set_font(sh, "fc", sh.l3, CLR.SELECTED_TEXT, -1) else
    local nci = color_index(r)
    set_font(sh, "fc", sh.l3, CLR.NET_COLORS[nci], nci)
  end

  -- 1 h trend: where the balance is now against the hour's average
  local avg = r.avg or 0
  local d = r.net - avg
  local band = math.max(1, math.abs(avg) * 0.05, r.c * 0.02)
  local arrow = d > band and "↑" or (d < -band and "↓" or "→")
  set_caption(sh, "ct", sh.lt, arrow)
  local tk = arrow .. fmt_net(r.net) .. fmt_net(avg)
  if sh.tk ~= tk then
    sh.tk = tk
    sh.lt.tooltip = { "production-plus.trend-cell", fmt_net(r.net), fmt_net(avg) }
    sh.lt.style.font_color = arrow == "↑" and CLR.COLOR_GREEN or (arrow == "↓" and CLR.COLOR_RED or CLR.COLOR_GREY)
  end

  -- headroom: what more the machines could make, and how much of them is in use
  local htext, htip
  if cap == nil then htext, htip = "…", { "production-plus.capacity-scanning" }
  elseif cap == false then htext, htip = "—", { "production-plus.capacity-none" }
  else
    local room = cap.cap - r.p
    local use = cap.cap > 0 and math.floor(r.p / cap.cap * 100 + 0.5) or 0
    htext = room > math.max(1, cap.cap * 0.02) and { "production-plus.head-cell", fmt_net(room), use } or { "production-plus.head-none", use }
    htip = { "production-plus.capacity-cell", fmt_amount(cap.cap), cap.n, cap.run }
  end
  local hk = cap and (cap.cap .. "/" .. r.p .. "/" .. cap.n .. "/" .. cap.run) or tostring(cap)
  if sh.hk ~= hk then sh.hk = hk; sh.lh.caption = htext; sh.lh.tooltip = htip end

  -- balance bar: deficit (left, red) | surplus (right, green), growing out of the divider
  local side = r.net < 0 and max.neg or max.pos
  local f = side > 0 and math.min(math.abs(r.net) / side, 1) or 0
  local w = math.floor(f * TG.METER_ROOM + 0.5)
  if w > 0 and w < 7 then w = 7 end
  if w > TG.METER_ROOM - 7 and w > 0 then w = TG.METER_ROOM end
  local bkey = r.net < 0 and -w or w
  if sh.bk ~= bkey then
    sh.bk = bkey
    local wr = r.net < 0 and w or 0
    local wg = r.net > 0 and w or 0
    sh.red.visible = wr > 0
    if wr > 0 then
      sh.red.style = wr < TG.METER_ROOM and "pp_pill_red_inset" or "pp_pill_red"
      sh.red.style.width = wr
    end
    sh.tl.visible = TG.METER_ROOM - wr > 0
    if TG.METER_ROOM - wr > 0 then sh.tl.style.width = TG.METER_ROOM - wr end
    sh.green.visible = wg > 0
    if wg > 0 then
      sh.green.style = wg < TG.METER_ROOM and "pp_pill_green_inset" or "pp_pill_green"
      sh.green.style.width = wg
    end
    sh.tr.visible = TG.METER_ROOM - wg > 0
    if TG.METER_ROOM - wg > 0 then sh.tr.style.width = TG.METER_ROOM - wg end
  end
end

---------------------------------------------------------------------------
-- Views
---------------------------------------------------------------------------

local function build_panel(parent, player, st, panel, slot, title)
  local f = parent.add { type = "frame", name = "pp_panel_" .. panel, direction = "vertical", style = "inside_deep_frame" }
  panel_header(f, st, panel, title)
  add_camera(f, player, st, slot, panel, nil, nil, nil, true)
  local g = st.graphs[slot]
  g.labels, g.rate = true, true   -- value labels at the line ends, "/m" on the axis
  -- legend chips: the lines on the graph; click one to hide or show it
  local chips = f.add { type = "flow", direction = "horizontal", name = "pp_chips" }
  chips.style.height = KIND.CHIPS_H
  chips.style.horizontal_spacing = 4
  chips.style.left_padding = 8
  chips.style.vertical_align = "center"
  local sp = f.add { type = "scroll-pane", name = "pp_sp", style = "statistics_scroll_pane", vertical_scroll_policy = "auto-and-reserve-space", horizontal_scroll_policy = "never" }
  -- (the vanilla statistics style has its own fixed width: match the panel's, so the panel
  -- narrows and widens with the window)
  sp.style.width = GRAPH_W
  sp.style.height = TG.LIST_H - KIND.CHIPS_H
  if st.kind == "pollution" and panel == "net" then
    sp.style.height = TG.LIST_H - PL.SUMMARY_H - KIND.CHIPS_H
    PL.build_summary(f, st, sp)
  end
  local t = sp.add { type = "table", name = "pp_t", column_count = ICN.CELL_COLS or 2 }
  t.style.horizontal_spacing = 8
  t.style.vertical_spacing = 8
  local em = sp.add { type = "label", caption = "" }
  em.style.font_color = CLR.LABEL
  em.style.single_line = false
  em.style.maximal_width = GRAPH_W - 40
  em.style.padding = { 8, 8 }
  em.visible = false
  st.views[slot] = { panel = panel, table = t, cells = {}, keys = {}, max = 0, kind = "cell", empty = em, chips = chips }
end

local TABLE_COLS = {
  { col = "item", key = "tc-item", width = nil, align = "left" },
  { col = "p", key = "tc-made", width = TG.COL_NUM },
  { col = "c", key = "tc-used", width = TG.COL_NUM },
  { col = "net", key = "tc-balance", width = TG.COL_NUM + TG.COL_GAP + TG.COL_BAR },
  { col = "trend", key = "tc-trend", width = TG.COL_TREND },
  { col = "head", key = "tc-head", width = TG.COL_HEAD },
}

local function build_table(parent, player, st)
  st.tsort = st.tsort or { col = "status", asc = true }
  local f = parent.add { type = "frame", name = "pp_panel_table", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  -- summary tiles (click one to show only those items)
  local tiles = f.add { type = "flow", direction = "horizontal", name = "pp_ttiles" }
  tiles.style.horizontal_spacing = 8
  tiles.style.padding = { 6, 8, 2, 8 }
  -- graph and the picked item's details
  local DW = math.floor(TG.TABLE_W * KIND.DET_W)
  local gr = f.add { type = "flow", direction = "horizontal" }
  gr.style.horizontal_spacing = 8
  gr.style.padding = { 4, 8, 0, 0 }
  add_camera(gr, player, st, 4, "net", TG.TABLE_W - DW - 16)
  local g = st.graphs[4]
  g.labels, g.rate = true, true
  local det = GB.region(gr, "pp_tdet", DW, GRAPH_H, true)

  local header = f.add { type = "flow", direction = "horizontal" }
  header.style.horizontal_spacing = TG.COL_GAP
  header.style.padding = { 8, 0, 4, 4 + TG.ROW_LEFT_PAD }
  header.style.height = 32
  header.style.horizontally_stretchable = true
  for _, c in ipairs(TABLE_COLS) do
    local active = st.tsort.col == c.col or (c.col == "item" and st.tsort.col == "status")
    local arrow = (st.tsort.col == c.col) and (st.tsort.asc and " [img=pp-sort-asc]" or " [img=pp-sort-desc]") or ""
    local l = header.add {
      type = "label", style = "caption_label",
      caption = { "", { "production-plus." .. c.key }, arrow },
      tooltip = { "", { "production-plus." .. c.key .. "-tooltip" }, "\n\n", { "production-plus.sort-tooltip" } },
      tags = { pp = "sort", col = c.col },
    }
    l.style.width = c.width or TG.COL_ITEM
    if c.width then l.style.horizontal_align = c.col == "net" and "center" or "right" end
    if not active then l.style.font_color = { 0.85, 0.85, 0.85 } end
  end
  local idle = header.add { type = "checkbox", state = st.tidle == true, caption = { "production-plus.t-show-idle" },
    tooltip = { "production-plus.t-show-idle-tooltip" }, tags = { pp = "tidle" } }
  idle.style.left_margin = 8

  local sp = f.add { type = "scroll-pane", style = "pp_table_scroll", vertical_scroll_policy = "auto-and-reserve-space", horizontal_scroll_policy = "never" }
  sp.style.height = TG.TABLE_H - KIND.TILES_H - GRAPH_H - 4 - 32 - 4
  sp.style.width = TG.TABLE_W
  local t = sp.add { type = "table", column_count = 1 }
  t.style.vertical_spacing = 6
  t.style.horizontally_stretchable = true
  st.views[4] = { panel = "net", table = t, cells = {}, keys = {}, max = 0, kind = "row", tiles = tiles, det = det, sigs = {}, el = {} }
end

-- Render rows [1..limit] of a view from its key list.
-- Render rows [from..limit] of a view. New rows cost the most, so at most `budget.n`
-- are created per tick; the rest are added on the following ticks (view.pending).
local function render_view(st, view, by_key, limit, from, budget)
  local panel = view.panel
  local totals = view.totals
  local color_by_key = view.colors
  local cells = view.cells
  local hl = view.hl
  local maxes = view.kind == "row" and view.maxes
  local n = #view.keys
  local upto = math.min(limit or n, n)
  view.pending = nil
  for i = from or 1, upto do
    local key = view.keys[i]
    local r = by_key[key] or zero_row(key, st.kind)
    local sh = cells[i]
    if not sh then
      if budget then
        if budget.n <= 0 then view.pending = true break end
        budget.n = budget.n - 1
      end
      sh = view.kind == "cell" and new_cell(view.table) or new_table_row(view.table)
      cells[i] = sh
    end
    if view.kind == "cell" then
      fill_cell(sh, st, r, panel, view.max, color_by_key, totals, hl)
    else
      fill_table_row(sh, st, r, maxes, color_by_key, totals, hl)
    end
  end
end

local function drop_extra_cells(view)
  local cells = view.cells
  for i = #cells, #view.keys + 1, -1 do
    if cells[i].el.valid then cells[i].el.destroy() end
    cells[i] = nil
  end
end

local function by_key_of(rows)
  local m = {}
  for _, r in ipairs(rows) do m[r.key] = r end
  return m
end

local function totals_of(rows)
  local t = { p = 0, c = 0 }
  for _, r in ipairs(rows) do t.p = t.p + r.p; t.c = t.c + r.c end
  return t
end

---------------------------------------------------------------------------
-- Refresh: full (re-read everything, re-sort, all rows) or hot (top rows only)
---------------------------------------------------------------------------

local SLICES = 6              -- every row is re-read once per SLICES * LIST_INTERVAL ticks
local DISCOVER_INTERVAL = 600 -- look for newly produced items every 10 s
local CREATE_PER_TICK = 40    -- new list rows per tick (spreads the cost of opening)

-- Raw keys behind the top rows of every view (merged rows expand to all their qualities).
local function hot_raw_keys(st)
  local set = {}
  local by_name
  for _, view in pairs(st.views) do
    for i = 1, math.min(HOT_ROWS, #view.keys) do
      local key = view.keys[i]
      if st.raw_map[key] then
        set[key] = true
      else
        local name = key:match("^(.*)|%*$")
        if name then
          if not by_name then
            by_name = {}
            for _, r in ipairs(st.raw_list) do
              local t = by_name[r.name]
              if not t then t = {}; by_name[r.name] = t end
              t[#t + 1] = r.key
            end
          end
          for _, k in ipairs(by_name[name] or {}) do set[k] = true end
        end
      end
    end
  end
  return set
end

-- Add rows for items that started being produced/consumed since the last look.
local function discover_keys(st, stats)
  local map, list = st.raw_map, st.raw_list
  local function add(n, q)
    local k = row_key(n, q)
    if map[k] then return end
    if not KIND.ok(st.kind, n) then return end
    local r = { name = n, quality = q, key = k, pn = 0, cn = 0, p = 0, c = 0, net = 0, nn = 0 }
    map[k] = r
    list[#list + 1] = r
    st.fresh = st.fresh or {}
    st.fresh[k] = true
  end
  for _, s in ipairs(stats) do
    if st.kind == "items" then
      for _, counts in ipairs({ s.input_quality_counts, s.output_quality_counts }) do
        for q, names in pairs(counts) do
          for n in pairs(names) do add(n, q) end
        end
      end
    else
      for _, counts in ipairs({ s.input_counts, s.output_counts }) do
        for n in pairs(counts) do add(n, nil) end
      end
    end
  end
end

-- Rows for one view, cached per quality filter for the duration of one refresh.
local function view_rows(st, pstate, cache)
  local q = st.kind == "items" and pstate.quality or "separate"
  local c = cache[q]
  if not c then
    local rows = apply_quality(st.raw_list, q, st.kind)
    c = { rows = rows, by_key = (rows == st.raw_list) and st.raw_map or by_key_of(rows) }
    cache[q] = c
  end
  return c
end

-- mode: "full"  re-read everything, re-sort, render every row (open / clicks)
--       "sort"  re-sort and render every row from the values read so far (every 60 ticks)
--       "hot"   re-read the top rows plus one slice of the rest, render the top rows (every 10 ticks)
local function refresh(player, mode)
  if mode == true then mode = "full" elseif mode == false or mode == nil then mode = "hot" end
  local st = get_state(player.index)
  st.pidx = player.index
  if not next(st.views) and not st.pt_view then return end
  local stats = stats_list(player, st)
  GB.cur = st

  if mode == "full" or not st.raw_list then
    st.raw_list = collect(player, st, stats)
    st.raw_map = by_key_of(st.raw_list)
    if st.kind == "pollution" then PL.translate(player, st.raw_list) end
    st.slice, st.discovered, st.fresh = 0, game.tick, nil
    mode = "full"
  else
    local set = hot_raw_keys(st)
    st.slice = ((st.slice or 0) + 1) % SLICES
    local list = st.raw_list
    -- the 1h average changes slowly: only re-read it for this slice, on the once-a-second pass
    local avgset = (mode == "sort" and st.view == "table" and (st.kind == "items" or st.kind == "fluids")) and {} or nil
    for i = st.slice + 1, #list, SLICES do
      set[list[i].key] = true
      if avgset then avgset[list[i].key] = true end
    end
    if st.fresh then
      for k in pairs(st.fresh) do set[k] = true; if avgset then avgset[k] = true end end
      st.fresh = nil
    end
    reread(st, stats, set, avgset)
    if mode == "sort" and game.tick - (st.discovered or 0) >= DISCOVER_INTERVAL then
      discover_keys(st, stats)
      st.discovered = game.tick
      if st.kind == "pollution" then PL.translate(player, st.raw_list) end
    end
  end

  local resort = mode ~= "hot"
  if st.kind == "pollution" and (mode == "full" or game.tick - (st.pl_tot_t or -1e9) >= PL.EVERY) then
    PL.update_totals(player, st, stats)
  end
  if resort and st.kind == "pollution" then PL.update_summary(player, st) end
  if resort and st.pt_view then PT.refresh(player, st) end
  local searching = resort and st.search and st.search ~= ""
  local percent = st.mode == "percent"
  local cache = {}
  local budget = { n = CREATE_PER_TICK }
  for slot, view in pairs(st.views) do
    local pstate = st.panels[view.panel]
    local c = view_rows(st, pstate, cache)
    local prows, by_key = c.rows, c.by_key
    if percent then
      if not c.totals then c.totals = totals_of(prows) end
      view.totals = c.totals
    else
      view.totals = view.totals or { p = 0, c = 0 }
    end
    view.by_key = by_key
    if resort or not view.colors then
      if searching then
        local kept = {}
        for _, r in ipairs(prows) do
          if matches_search(player.index, st, r.name) then kept[#kept + 1] = r end
        end
        prows = kept
      end
      st.pins = st.pins or {}
      local pins = st.pins[st.kind]
      if searching and pins then
        local kept = {}
        for _, k in ipairs(pins) do
          if matches_search(player.index, st, k:match("^(.*)|[^|]*$")) then kept[#kept + 1] = k end
        end
        pins = kept
      end
      if view.kind == "row" then
        -- a pick belongs to its tab (an item picked on Items isn't a fluid on Fluids)
        if st.tpick then
          local nm = st.tpick:match("^(.*)|[^|]*$") or st.tpick
          if st.tpick_kind ~= st.kind or not KIND.proto(st.kind, nm) then st.tpick, st.tpick_kind, st.tdet = nil, nil, nil end
        end
        prows = KIND.t_filter(player, st, view, prows)
      end
      local list, pinned = order_list(view.panel, prows, pstate, st.kind, pins,
        view.kind == "row" and table_sorter(st) or nil)
      view.pinned = pinned
      local hl = {}
      for _, k in ipairs(pstate.picks or {}) do hl[k] = true end   -- highlight = on the graph by choice
      if view.kind == "row" then hl = {}; if st.tpick then hl[st.tpick] = true end end
      local gsk = KIND.gsel(st, view.panel)
      if view.kind ~= "row" then for k in pairs(gsk) do hl[k] = true end end
      view.hl = hl
      local g = graphed(pstate, list)
      view.colors = {}
      local hidden = st.hidden and st.hidden[st.kind] or {}
      local shown = {}
      for _, r in ipairs(g) do
        view.colors[r.key] = KIND.color_slot(st, r.key)
        if not hidden[r.key] then shown[#shown + 1] = r end
      end
      if view.kind == "row" and st.tpick then
        KIND.t_focus(player, st, slot, by_key[st.tpick] or zero_row(st.tpick, st.kind))
      elseif view.kind == "row" then
        KIND.t_overview(st, slot, prows)
      else
        set_series(st, slot, view.panel, shown)
      end
      -- auto-fit: items picked (rows or Table view pick) or lines narrowed with the chips
      local gr = st.graphs[slot]
      if gr then
        local fit, sig
        if view.kind == "row" then
          fit = st.tpick and true or nil
          sig = tostring(st.tpick)
        else
          local sel = KIND.fitsel(st, view.panel)
          local keys = {}
          for _, r in ipairs(shown) do if sel[r.key] then keys[#keys + 1] = r.key end end
          if #keys > 0 then
            fit = {}
            for _, k in ipairs(keys) do fit[k] = true end
            sig = table.concat(keys, ",")
          end
        end
        if (gr.afit_sig or "") ~= (sig or "") then KIND.set_fit(st, gr, fit, sig) end
        KIND.set_sel(gr, gsk)
        local rs = gr.zkey and st.gz_rs and st.gz_rs[gr.zkey]
        if rs and rs.valid then rs.enabled = gr.sel ~= nil end
        gr.pin_pi, gr.pin_tq = player.index, tps(st) * GROUP
      end
      KIND.chips(st, view, g, hidden)
      if view.kind == "row" then KIND.t_details(player, st, view, by_key) end
      local keys, max = {}, 0
      for i, r in ipairs(list) do
        keys[i] = r.key
        local v = KIND.pval(st, r, view.panel)
        if v > max then max = v end
      end
      view.keys, view.max = keys, max
      view.maxes = { neg = max, pos = max }
      if view.empty and view.empty.valid then
        local show = searching and #keys == 0 or false
        if view.empty.visible ~= show then view.empty.visible = show end
        if show then view.empty.caption = { "production-plus.search-no-match", st.search } end
      end
      -- top rows now; the rest catch up over the next ticks (continue_views)
      render_view(st, view, by_key, math.min(HOT_ROWS, #keys), 1, budget)
      view.cursor = view.pending and (#view.cells + 1) or (HOT_ROWS + 1)
      if view.cursor > #keys then view.cursor = nil; drop_extra_cells(view) end
    else
      render_view(st, view, by_key, HOT_ROWS)
    end
  end
end

-- After a re-sort, update (and create) the remaining rows a chunk per tick.
local UPDATE_PER_TICK = 120
local function continue_views(st)
  local budget
  for _, view in pairs(st.views) do
    if view.cursor and view.by_key then
      budget = budget or { n = CREATE_PER_TICK }
      local from = view.cursor
      local upto = math.min(#view.keys, from + UPDATE_PER_TICK - 1)
      render_view(st, view, view.by_key, upto, from, budget)
      view.cursor = view.pending and (#view.cells + 1) or (upto + 1)
      if view.cursor > #view.keys then
        view.cursor = nil
        drop_extra_cells(view)
      end
    end
  end
end

local build_window
local build_settings  -- defined in the Settings section

---------------------------------------------------------------------------
-- Power tab: every electric network on the surface in one list
---------------------------------------------------------------------------

local PW = {}   -- Power tab settings
PW.SCAN_INTERVAL = 3600      -- rescan networks every 60 s while the tab is open
PW.POLES_PER_TICK = 400      -- the scan is spread over ticks
PW.ALL = "__all__"
PW.NUM, PW.SAT, PW.STORE, PW.CHARGE, PW.EMPTY, PW.BTNS = 120, 110, 150, 180, 90, 96
PW.NAME = TG.ROW_INNER_W - (PW.NUM * 2 + PW.SAT + PW.STORE + PW.CHARGE + PW.EMPTY + PW.BTNS) - 7 * TG.COL_GAP

-- UI Tweaks: window width / height in percent of the standard 1692 x 796. The width goes to
-- the graphs and the table's name column, the height to the lists; text and buttons keep
-- their size. Set from the player's settings before the window is built or refreshed.
TG.BASE_W, TG.BASE_H, TG.BASE_LIST, TG.BASE_GRAPH_H = 1692, 796, 560, 200
TG.SIZE = { MIN_W = 85, MIN_H = 80, MAX = 200, STEP = 5, BIG = 25, FINE = 1 }
TG.CHROME_W, TG.CHROME_H = 28, 150   -- the window's frame, title bar, time buttons and tabs around the content (measured)
TG.LIST_H = TG.BASE_LIST
TG.DEF = { ["pp-win-w"] = 85, ["pp-win-h"] = 80 }   -- default window size, % of the standard size
function TG.pct(player, key)
  local v = TG.DEF[key] or 100
  pcall(function() v = player.mod_settings[key].value end)
  return tonumber(v) or TG.DEF[key] or 100
end
function TG.resize(player)
  local W = math.floor(TG.BASE_W * TG.pct(player, "pp-win-w") / 100 + 0.5)
  local H = math.floor(TG.BASE_H * TG.pct(player, "pp-win-h") / 100 + 0.5)
  if W == TG.TABLE_W and H == TG.TABLE_H then return end
  TG.TABLE_W, TG.TABLE_H = W, H
  TG.ROW_INNER_W = W - 8 - TG.SCROLLBAR_W - TG.ROW_LEFT_PAD - TG.ROW_RIGHT_PAD
  TG.COL_ITEM = TG.ROW_INNER_W - (TG.COL_NUM * 3 + TG.COL_BAR + TG.COL_TREND + TG.COL_HEAD) - 6 * TG.COL_GAP
  PW.NAME = TG.ROW_INNER_W - (PW.NUM * 2 + PW.SAT + PW.STORE + PW.CHARGE + PW.EMPTY + PW.BTNS) - 7 * TG.COL_GAP
  GRAPH_W = math.floor((W - 24) / 3)   -- Columns view: three panels, two 12 px gaps
  -- height: graphs and lists grow together, so the window keeps its proportions
  local k = H / TG.BASE_H
  GRAPH_H = math.floor(TG.BASE_GRAPH_H * k + 0.5)
  TG.LIST_H = H - 36 - GRAPH_H
  -- Columns view cells: as many columns as fit (at least 220 px each), sharing the width
  local avail = GRAPH_W - 8
  local cols = math.max(1, math.floor((avail + 8) / (ICN.CELL_MIN + 8)))
  ICN.CELL_COLS = cols
  ICN.CELL_W = math.floor((avail - 8 * (cols - 1)) / cols)
  -- Pollution strips and the Vulcanus territory map follow the height
  PL.STRIP.H0, PL.STRIP.LAST_H0 = PL.STRIP.H0 or PL.STRIP.H, PL.STRIP.LAST_H0 or PL.STRIP.LAST_H
  PL.STRIP.H = math.floor(PL.STRIP.H0 * k + 0.5)
  PL.STRIP.LAST_H = math.floor(PL.STRIP.LAST_H0 * k + 0.5)
  if EV.V then
    EV.V.MAP_H0 = EV.V.MAP_H0 or EV.V.MAP_H
    EV.V.MAP_H = math.floor(EV.V.MAP_H0 * k + 0.5)
  end
  -- Logistics sub-tabs: the two panes share the width in the same proportion
  if LG.SUB then
    LG.SUB.TILE_W0 = LG.SUB.TILE_W0 or LG.SUB.TILE_W
    LG.SUB.TILE_W = math.floor(LG.SUB.TILE_W0 * W / TG.BASE_W)
    LG.SUB.LW0, LG.SUB.RW0 = LG.SUB.LW0 or LG.SUB.LW, LG.SUB.RW0 or LG.SUB.RW
    LG.SUB.LW = math.floor(LG.SUB.LW0 * W / TG.BASE_W)
    LG.SUB.RW = math.floor(LG.SUB.RW0 * W / TG.BASE_W)
  end
end
-- Largest percentages that still fit the player's screen.
function TG.max_pct(player)
  local mw, mh = TG.SIZE.MAX, TG.SIZE.MAX
  pcall(function()
    local res, sc = player.display_resolution, player.display_scale or 1
    mw = math.floor(((res.width / sc) - TG.CHROME_W - 8) / TG.BASE_W * 100)
    mh = math.floor(((res.height / sc) - TG.CHROME_H - 8) / TG.BASE_H * 100)
  end)
  return math.max(100, math.min(TG.SIZE.MAX, mw)), math.max(100, math.min(TG.SIZE.MAX, mh))
end
PW.FORMAT = 4                -- bump when the saved network data changes shape
PW.COMPASS = { "E", "SE", "S", "SW", "W", "NW", "N", "NE" }
PW.GROUP_CELL = 16           -- tiles; power groups: similar buildings in touching cells
PW.MIN_W = 50000             -- W at full load; smaller buildings never form power groups
PW.NO_GROUP = { inserter = true, loader = true, ["loader-1x1"] = true }   -- never form power groups
PW.ACTIVE_SHARE = 0.1        -- a power group is active when this share of it is working
PW.NET_ROW_H = 58            -- px: one row of the Power tab's network list (it holds up to four)
PW.GRAPHS = {                -- the Power tab's three graphs
  { key = "production", slot = 5, panel = "power", field = 1 },
  { key = "consumption", slot = 6, panel = "power", field = 2 },
  { key = "net", slot = 7, panel = "net" },
}
PW.GRAPH_LINES = { production = 6, consumption = 8 }   -- building types graphed at most
PW.DCLICK = 20               -- ticks: two clicks on a group row this close open the map
PW.PG_BUDGET = 400           -- buildings looked at per tick while the Power tab gathers groups
PW.PG_TTL = 3600             -- ticks the Power tab's groups are reused
PW.SHOW = { MIN = 0, MAX = 10000, STEP = 5, DEFAULT = 10 }   -- MW: smallest group shown (gear setting)
function PW.bound_text(v, bound)
  if bound == "max" and v <= 0 then return "" end
  return PW.fmt_min(v)
end

-- After a cut-off changed: the Power tab's boxes show it and its lists follow.
function PW.pg_sync(player, st, what)
  local views = st.power_view and st.power_view.pg
  local v = views and views[what]
  if not v then return end
  for bound, tf in pairs(v.fields or {}) do
    if tf.valid then
      tf.text = PW.bound_text(bound == "max" and PW.show_max(player, what) or PW.show_min(player, what), bound)
    end
  end
  PW.pg_fill(player, st)
end

-- "5", "2.5", "0.25": no trailing zeros.
function PW.fmt_min(v)
  local t = string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")
  return t
end

-- Typed into the gear settings: store it and redraw an open power overlay.
PW.MIN_SETTING = { producers = "pp-power-min-prod", consumers = "pp-power-min-cons" }
PW.MAX_SETTING = { producers = "pp-power-max-prod", consumers = "pp-power-max-cons" }
-- bound "min" or "max"; an empty max means no upper limit (stored as 0)
function PW.set_min(player, st, what, text, redraw, bound)
  local names = bound == "max" and PW.MAX_SETTING or PW.MIN_SETTING
  if not names[what] then return end
  local v = tonumber(text)
  if not v then
    if bound == "max" and (text or ""):gsub("%s", "") == "" then v = 0 else return end
  end
  v = math.max(PW.SHOW.MIN, math.min(PW.SHOW.MAX, v))
  write_setting(player, names[what], v)
  local m = st.gr_map
  if redraw and m and m.power and m.ov == what then
    local surface = game.surfaces[m.surface]
    local pw = storage.ov_power and storage.ov_power[player.index]
    if not (pw and pw.surface == m.surface and pw.power) then pw = { power = power_state(st) } end
    local k = m.ov
    GR.finish(player, st)
    if surface then GR.ov_show(player, st, k, surface, GR.ov_power_groups(player, st, pw, surface, k)) end
  end
end

function PW.show_max(player, what)   -- 0: no upper limit
  local v
  pcall(function() v = player.mod_settings[PW.MAX_SETTING[what] or PW.MAX_SETTING.consumers].value end)
  if type(v) ~= "number" then v = 0 end
  return math.max(0, math.min(PW.SHOW.MAX, v))
end

function PW.show_min(player, what)
  local v
  local name = PW.MIN_SETTING[what] or PW.MIN_SETTING.consumers
  pcall(function() v = player.mod_settings[name].value end)
  if type(v) ~= "number" then v = PW.SHOW.DEFAULT end
  return math.max(PW.SHOW.MIN, math.min(PW.SHOW.MAX, v))
end
PW.CACHE_TICKS = 12          -- network statistics are read at most once per graph sample
PW.LIST_INTERVAL = 30        -- ticks between Power list refreshes



local function power_state(st)
  st.power = st.power or {}
  local ps = st.power
  if ps.format ~= PW.FORMAT then
    -- data from an older build: drop the network list and scan again (names are kept)
    ps.nets, ps.scan, ps.scan_started, ps.sel, ps.renaming = {}, nil, nil, nil, nil
    ps.hist, ps.rate = {}, {}
    ps.format = PW.FORMAT
  end
  ps.nets = ps.nets or {}
  ps.names = ps.names or {}
  ps.hist = ps.hist or {}
  ps.rate = ps.rate or {}
  return ps
end

local function power_surfaces(player, st)
  if st.surface == UNIVERSE then
    local list = {}
    for _, s in pairs(game.surfaces) do
      if s.valid and s.name ~= GRAPH_SURFACE then list[#list + 1] = s end
    end
    return list
  end
  return { resolve_surface(player, st) }
end

local function start_power_scan(player, st)
  local ps = power_state(st)
  local poles = {}
  for _, s in ipairs(power_surfaces(player, st)) do
    for _, p in ipairs(s.find_entities_filtered { type = "electric-pole", force = player.force }) do
      poles[#poles + 1] = p
    end
  end
  ps.scan = { poles = poles, i = 1, sub = {}, found = {} }
  ps.scan_started = game.tick
  ps.scan_where = PW.where(st, player)
end

-- Entity names that produce / consume on a network, biggest first (from its statistics).
local function flow_names(net)
  local prod, cons = {}, {}
  local ok = pcall(function()
    for name, v in pairs(net.statistics.output_counts) do prod[#prod + 1] = { name, v } end
    for name, v in pairs(net.statistics.input_counts) do cons[#cons + 1] = { name, v } end
  end)
  if not ok then return {}, {}, {} end
  -- accumulators are storage, not producers or consumers: kept apart
  local acc, seen = {}, {}
  local function names(list)
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local out = {}
    for _, e in ipairs(list) do
      local p = prototypes.entity[e[1]]
      if p and p.type == "accumulator" then
        if not seen[e[1]] then seen[e[1]] = true; acc[#acc + 1] = e[1] end
      else
        out[#out + 1] = e[1]
      end
    end
    return out
  end
  return names(prod), names(cons), acc
end

local function power_scan_step(st)
  local ps = st.power
  local sc = ps and ps.scan
  if not sc then return end
  local poles = sc.poles
  local last = math.min(#poles, sc.i + PW.POLES_PER_TICK - 1)
  for k = sc.i, last do
    local p = poles[k]
    if p.valid then
      local id = p.electric_network_id
      if id then
        local f = sc.sub[id]
        if not f then
          local sub = p.electric_network
          local net = sub and sub.valid and sub.parent_network
          if net and net.valid then
            local key = id
            for _, s2 in ipairs(net.sub_networks) do if s2.id < key then key = s2.id end end
            f = { key = tostring(key), net = net, surface = p.surface.index, subs = {} }
            sc.found[#sc.found + 1] = f
            for _, s2 in ipairs(net.sub_networks) do sc.sub[s2.id] = f; f.subs[s2.id] = true end
            f.subs[id] = true
            sc.sub[id] = f
          end
        end
        if f then
          -- bounding box of the network's poles
          local pos = p.position
          if not f.x1 then
            f.x1, f.y1, f.x2, f.y2 = pos.x, pos.y, pos.x, pos.y
          else
            if pos.x < f.x1 then f.x1 = pos.x end
            if pos.y < f.y1 then f.y1 = pos.y end
            if pos.x > f.x2 then f.x2 = pos.x end
            if pos.y > f.y2 then f.y2 = pos.y end
          end
        end
      end
    end
  end
  sc.i = last + 1
  if sc.i > #poles then
    for _, f in ipairs(sc.found) do
      f.prod_names, f.cons_names, f.acc_names = flow_names(f.net)
      f.cx, f.cy = (f.x1 + f.x2) / 2, (f.y1 + f.y2) / 2
    end
    ps.nets = sc.found
    ps.scan = nil
  end
end

local function find_net(ps, key)
  for _, n in ipairs(ps.nets) do
    if n.key == key then return n end
  end
end

-- Actual production / consumption in watts: the network's own statistics over the
-- last 5 s (same data as vanilla's power window). Cached per tick.
-- Watts for one building type in an electric network, over the last 5 s.
-- The statistics hold energy per tick (J), averaged over the time frame: x60 gives watts.
function PW.flow_w(stats, name, cat)
  return stats.get_flow_count { name = name, category = cat, precision_index = defines.flow_precision_index.five_seconds, count = false } * 60
end

local function power_values(n)
  if n.vt and game.tick - n.vt < PW.CACHE_TICKS then return n.vp, n.vd, n.vs, n.ve, n.vc end
  local net = n.net
  local stats = net.statistics
  local idx = defines.flow_precision_index.five_seconds
  local p, d = 0, 0
  for _, name in ipairs(n.prod_names or {}) do p = p + PW.flow_w(stats, name, "output") end
  for _, name in ipairs(n.cons_names or {}) do d = d + PW.flow_w(stats, name, "input") end
  local f = net.flow_last_tick
  local sat = nil
  if d > 0 then
    sat = f.consumption_satisfaction or 1
    if sat > 1.0001 then sat = sat / 100 end
  end
  n.vt, n.vp, n.vd, n.vs, n.ve, n.vc = game.tick, p, d, sat, f.accumulator_energy or 0, f.accumulator_capacity or 0
  return p, d, sat, n.ve, n.vc
end

power_sample = function(st, desc)
  local ps = st.power
  if not ps then return { 0, 0 } end
  local p, d = 0, 0
  for _, n in ipairs(ps.nets) do
    if n.net.valid and (desc.net_key == PW.ALL or n.key == desc.net_key) then
      if desc.ename then
        -- one building type
        pcall(function()
          local stats = n.net.statistics
          p = p + PW.flow_w(stats, desc.ename, "output")
          d = d + PW.flow_w(stats, desc.ename, "input")
        end)
      else
        local np, nd = power_values(n)
        p, d = p + np, d + nd
      end
    end
  end
  return { p, d }
end


-- Production vs demand graph (0.3.3): per sample, the selected networks' production
-- (producers' output) and demand (consumers' input) in watts, read from the game's own
-- history so the graph is full the moment it opens. Brownouts are shaded red.
PW.PD_COLORS = { production = { r = 0.95, g = 0.78, b = 0.2 }, demand = { r = 0.35, g = 0.6, b = 1 } }
PW.BROWNOUT = 1.01   -- demand this much above production counts as a brownout

function PW.read_hist(st, desc, b, n)
  local ps = st.power
  if not ps then return end
  local k
  if not b.head or n - b.head >= SAMPLES - 2 then k = SAMPLES else k = math.min(SAMPLES, n - b.head + 2) end
  if b.head == n and b.data[n] then k = 1 end
  local idx = defines.flow_precision_index[graph_key(st)]
  local nets = {}
  for _, nn in ipairs(ps.nets or {}) do
    if nn.net.valid and (desc.net_key == PW.ALL or nn.key == desc.net_key) then nets[#nets + 1] = nn end
  end
  for i = 1, k do
    local p, d = 0, 0
    for _, nn in ipairs(nets) do
      pcall(function()
        local stats = nn.net.statistics
        if desc.ename then
          -- one building type: what it gave (producers) or drew (consumers)
          local cat = desc.field == 1 and "output" or "input"
          local v = stats.get_flow_count { name = desc.ename, category = cat, precision_index = idx, sample_index = i, count = false } * 60
          if desc.field == 1 then p = p + v else d = d + v end
          return
        end
        for _, name in ipairs(nn.prod_names or {}) do
          p = p + stats.get_flow_count { name = name, category = "output", precision_index = idx, sample_index = i, count = false } * 60
        end
        for _, name in ipairs(nn.cons_names or {}) do
          d = d + stats.get_flow_count { name = name, category = "input", precision_index = idx, sample_index = i, count = false } * 60
        end
      end)
    end
    b.data[n - i + 1] = { p, d }
  end
  if b.head then
    for m = b.head - SAMPLES - SMOOTH - GROUP - k, n - SAMPLES - SMOOTH - GROUP - 1 do b.data[m] = nil end
  end
  b.head = n
end

-- Red fill between the lines wherever demand runs above production.
function PW.draw_brownout(g, o, qh, surface, players, from_q)
  g.gaps = g.gaps or {}
  local first_q = qh - POINTS + 1
  for q, obj in pairs(g.gaps) do
    if q < first_q or q >= (from_q or first_q) then
      if obj.valid then obj.destroy() end
      g.gaps[q] = nil
    end
  end
  if g.storms then
    -- Fulgora: shade where the accumulators charge (a storm)
    local C = g.vals[1]
    if not C then return end
    for q = math.max(from_q or first_q, first_q + 1), qh do
      local c0, c1 = C[q - 1], C[q]
      if c0 and c1 and c1 > c0 + 0.05 then
        local x0, x1 = world_x(g, o, q - 1), world_x(g, o, q)
        local yt, yb = o.y + ypx(g, g.ymax) * PX, o.y + ypx(g, g.ymin or 0) * PX
        g.gaps[q] = rendering.draw_polygon {
          color = { r = 0.2, g = 0.16, b = 0.42, a = 0.5 },
          vertices = { { x0, yt }, { x0, yb }, { x1, yt }, { x1, yb } },
          surface = surface, players = players }
      end
    end
    return
  end
  local P, D = g.vals[1], g.vals[2]
  if not (P and D) then return end
  for q = math.max(from_q or first_q, first_q + 1), qh do
    local p0, p1, d0, d1 = P[q - 1], P[q], D[q - 1], D[q]
    if p0 and p1 and d0 and d1 and (d0 > p0 * PW.BROWNOUT or d1 > p1 * PW.BROWNOUT) then
      local x0, x1 = world_x(g, o, q - 1), world_x(g, o, q)
      local function y(v) return o.y + ypx(g, v) * PX end
      g.gaps[q] = rendering.draw_polygon {
        color = { r = 0.6, g = 0.1, b = 0.08, a = 0.45 },
        vertices = {
          -- vertices are plain positions in 2.x (array[ScriptRenderTarget])
          { x0, y(math.max(d0, p0)) }, { x0, y(p0) },
          { x1, y(math.max(d1, p1)) }, { x1, y(p1) },
        },
        surface = surface, players = players }
    end
  end
end

-- the graph engine is above PW; it reaches these through PL
PL.pw_read, PL.pw_brownout = PW.read_hist, PW.draw_brownout

-- The networks the Power tab shows (the selected one, or all).
function PW.sel_nets(st)
  local ps = st.power
  local out = {}
  for _, nn in ipairs(ps and ps.nets or {}) do
    if nn.net.valid and (not ps.sel or nn.key == ps.sel) then out[#out + 1] = nn end
  end
  return out
end

-- Accumulator charge in % at the end of each of the newest k samples (1 = newest), rebuilt
-- backwards from the charge now with the accumulators' own in/out statistics (they lose
-- nothing, so what went in minus what came out is the change in charge).
function PW.acc_hist(nets, key, k)
  local idx = defines.flow_precision_index[key]
  local dt = TICKS_PER_SAMPLE[key] or 1
  local e, cap = 0, 0
  for _, nn in ipairs(nets) do
    local _, _, _, ne, nc = power_values(nn)
    e, cap = e + (ne or 0), cap + (nc or 0)
  end
  if cap <= 0 then return nil end
  local out, cur = {}, e
  for i = 1, k do
    out[i] = cur / cap * 100
    local d = 0
    for _, nn in ipairs(nets) do
      pcall(function()
        local stats = nn.net.statistics
        for _, nm in ipairs(nn.acc_names or {}) do
          d = d + stats.get_flow_count { name = nm, category = "input", precision_index = idx, sample_index = i, count = false }
            - stats.get_flow_count { name = nm, category = "output", precision_index = idx, sample_index = i, count = false }
        end
      end)
    end
    cur = math.max(0, math.min(cap, cur - d * dt))
  end
  return out, cap, e
end

function PL.pw_acc(st, desc, b, n)
  if b.head == n then return end
  local k = (not b.head or n - b.head >= SAMPLES - 2) and SAMPLES or (n - b.head)
  local out = PW.acc_hist(PW.sel_nets(st), graph_key(st), k)
  if k == SAMPLES then b.data = {} end
  for i, v in ipairs(out or {}) do b.data[n - i + 1] = { v } end
  for m = n - SAMPLES - SMOOTH - GROUP - k - 2, n - SAMPLES - SMOOTH - GROUP - 1 do b.data[m] = nil end
  b.head = n
end

local function net_place(player, n)
  if not n.cx then return { "production-plus.net-unknown" } end
  local ok, spawn = pcall(function() return player.force.get_spawn_position(game.surfaces[n.surface]) end)
  spawn = ok and spawn or { x = 0, y = 0 }
  local dx, dy = n.cx - spawn.x, n.cy - spawn.y
  local dist = math.sqrt(dx * dx + dy * dy)
  if dist < 64 then return { "production-plus.net-spawn" } end
  local a = (math.atan2 or math.atan)(dy, dx)   -- y grows south
  local i = math.floor((a / (2 * math.pi)) * 8 + 0.5) % 8 + 1
  local d = dist >= 1000 and string.format("%.1f km", dist / 1000) or string.format("%d m", math.floor(dist / 10 + 0.5) * 10)
  return PW.COMPASS[i] .. " · " .. d
end

local function net_icons(n)
  local parts = {}
  local p = n.prod_names and n.prod_names[1]
  local c = n.cons_names and n.cons_names[1]
  if p and prototypes.entity[p] then parts[#parts + 1] = "[entity=" .. p .. "]" end
  if c and prototypes.entity[c] then
    if #parts > 0 then parts[#parts + 1] = " → " end
    parts[#parts + 1] = "[entity=" .. c .. "]"
  end
  return table.concat(parts)
end

local function net_label(player, ps, n)
  local place = ps.names[n.key] or net_place(player, n)
  local icons = net_icons(n)
  if icons == "" then return place end
  return { "", place, "    ", icons }
end

local function pick_sprite(...)
  for _, p in ipairs({ ... }) do
    if helpers.is_valid_sprite_path(p) then return p end
  end
  return "utility/questionmark"
end

-- Charge meter: [fill (round left)][track (round right)], or a full / empty piece.
local function set_charge(sh, f)
  local key = f and math.floor(f * 200 + 0.5) or -1
  if sh.ck == key then return end
  sh.ck = key
  if not f then
    sh.fill.visible = false
    sh.track.visible = true
    sh.track.style = "pp_track_full"
    sh.track.style.width = PW.CHARGE
    return
  end
  local w = math.floor(f * PW.CHARGE + 0.5)
  if w > 0 and w < 7 then w = 7 end
  if w >= PW.CHARGE - 6 then w = PW.CHARGE end
  local low = f < 0.2
  sh.fill.visible = w > 0
  if w > 0 then
    if w == PW.CHARGE then
      sh.fill.style = low and "pp_fill_red_full" or "pp_fill_green_full"
    else
      sh.fill.style = low and "pp_fill_red" or "pp_fill_green"
    end
    sh.fill.style.width = w
  end
  sh.track.visible = w < PW.CHARGE
  if w < PW.CHARGE then
    sh.track.style = w == 0 and "pp_track_full" or "pp_track_right"
    sh.track.style.width = PW.CHARGE - w
  end
end

local function new_power_row(t)
  local box = t.add { type = "frame", style = "pp_row" }
  box.style.horizontally_stretchable = true
  local row = box.add { type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = TG.COL_GAP
  row.style.left_padding = TG.ROW_LEFT_PAD
  row.style.right_padding = TG.ROW_RIGHT_PAD
  row.style.height = 48
  local cell = row.add { type = "flow", direction = "horizontal" }
  cell.style.width = PW.NAME
  cell.style.vertical_align = "center"
  local name = cell.add { type = "label" }
  name.style.font = "default-bold"
  name.style.maximal_width = PW.NAME
  local function num(w)
    local l = row.add { type = "label" }
    l.style.width = w
    l.style.horizontal_align = "right"
    return l
  end
  local lp, ld, ls, le = num(PW.NUM), num(PW.NUM), num(PW.SAT), num(PW.STORE)
  local meter = row.add { type = "flow", direction = "horizontal" }
  meter.style.width = PW.CHARGE
  meter.style.horizontal_spacing = 0
  meter.style.vertical_align = "center"
  local fill = meter.add { type = "frame", style = "pp_fill_green" }
  fill.visible = false
  local track = meter.add { type = "frame", style = "pp_track_full" }
  track.style.width = PW.CHARGE
  local lt = num(PW.EMPTY)
  local btns = row.add { type = "flow", direction = "horizontal" }
  btns.style.width = PW.BTNS
  btns.style.horizontal_spacing = 4
  local mp = btns.add { type = "sprite-button", style = "tool_button", tooltip = { "production-plus.net-producers-tooltip" } }
  local mc = btns.add { type = "sprite-button", style = "tool_button", tooltip = { "production-plus.net-consumers-tooltip" } }
  local ren = btns.add { type = "sprite-button", style = "tool_button",
    sprite = pick_sprite("utility/rename_icon", "utility/rename_icon_small_white", "utility/edit"), tooltip = { "production-plus.net-rename-tooltip" } }
  -- everything except the two buttons selects the row
  local clickable = { box, row, cell, name, lp, ld, ls, le, meter, fill, track, lt, btns }
  return { el = box, base = "pp_row", cell = cell, name = name, lp = lp, ld = ld, ls = ls, le = le, lt = lt,
    fill = fill, track = track, mp = mp, mc = mc, ren = ren, clickable = clickable }
end

local function fill_power_row(player, sh, st, r, sel)
  local ps = st.power
  local key = r.n.key
  if sh.key ~= key then
    sh.key = key
    for _, el in ipairs(sh.clickable) do
      if el.valid then el.tags = { pp = "net_sel", key = key } end
    end
    sh.mp.tags = { pp = "net_find", key = key, what = "producers" }
    sh.mc.tags = { pp = "net_find", key = key, what = "consumers" }
    sh.ren.tags = { pp = "net_rename", key = key }
    sh.label = nil
  end
  local pn = r.n.prod_names and r.n.prod_names[1]
  local cn = r.n.cons_names and r.n.cons_names[1]
  local ikey = tostring(pn) .. "|" .. tostring(cn)
  if sh.ikey ~= ikey then
    sh.ikey = ikey
    sh.mp.sprite = pick_sprite(pn and ("entity/" .. pn) or "", "item/steam-engine", "utility/map")
    sh.mc.sprite = pick_sprite(cn and ("entity/" .. cn) or "", "item/small-electric-pole", "utility/map")
  end
  -- rename field
  if ps.renaming == key then
    if not (sh.tf and sh.tf.valid) then
      sh.name.visible = false
      sh.tf = sh.cell.add { type = "textfield", text = ps.names[key] or "", tags = { pp = "net_name", key = key } }
      sh.tf.style.width = PW.NAME - 20
      sh.tf.focus()
    end
  elseif sh.tf then
    if sh.tf.valid then sh.tf.destroy() end
    sh.tf = nil
    sh.name.visible = true
    sh.label = nil
  end
  local lkey = (ps.names[key] or "") .. "|" .. tostring(r.n.cx) .. "|" .. tostring(r.n.prod_names and r.n.prod_names[1]) .. "|" .. tostring(r.n.cons_names and r.n.cons_names[1])
  if sh.label ~= lkey then
    sh.label = lkey
    local label = net_label(player, ps, r.n)
    sh.name.caption = label
    local tip = { "production-plus.net-select-tooltip", label }
    for _, el in ipairs(sh.clickable) do
      if el.valid then el.tooltip = tip end
    end
  end

  if sh.sel ~= sel then
    sh.sel = sel
    sh.el.style = sel and "pp_cell_selected" or "pp_row"
    local tc = sel and CLR.SELECTED_TEXT or CLR.WHITE
    for _, l in ipairs({ sh.name, sh.lp, sh.ld, sh.le }) do l.style.font_color = tc end
    sh.fc, sh.tc = nil, nil
  end
  set_caption(sh, "c1", sh.lp, fmt_power(r.p))
  set_caption(sh, "c2", sh.ld, fmt_power(r.d))
  set_caption(sh, "c3", sh.ls, r.sat and string.format("%.1f%%", r.sat * 100) or "—")
  local sci = sel and -1 or (r.sat == nil and 0 or (r.sat < 0.995 and 1 or 2))
  set_font(sh, "fc", sh.ls, sci == -1 and CLR.SELECTED_TEXT or CLR.NET_COLORS[sci], sci)
  set_caption(sh, "c4", sh.le, r.cap > 0 and fmt_energy(r.e) or "—")
  set_charge(sh, r.cap > 0 and math.min(r.e / r.cap, 1) or nil)
  set_caption(sh, "c5", sh.lt, r.tte and fmt_duration(r.tte) or "—")
  local tci = sel and -1 or ((r.tte and r.tte < 600) and 1 or 0)
  set_font(sh, "tc", sh.lt, tci == -1 and CLR.SELECTED_TEXT or CLR.NET_COLORS[tci], tci)
end

-- Rows for every network; idle ones (no production, no demand) are split off.
local function power_rows(st)
  local ps = st.power
  local rows, idle = {}, 0
  for i, n in ipairs(ps.nets) do
    if n.net.valid then
      local p, d, sat, e, cap = power_values(n)
      local h = ps.hist[n.key]
      if not h or game.tick - h.t >= 60 then
        if h and game.tick > h.t then ps.rate[n.key] = (e - h.e) / ((game.tick - h.t) / 60) end
        ps.hist[n.key] = { e = e, t = game.tick }
      end
      local rate = ps.rate[n.key] or 0
      local tte = (rate < -1 and e > 0) and (e / -rate) or nil
      local is_idle = p < 1 and d < 1 and cap == 0
      if is_idle then idle = idle + 1 end
      if not is_idle or ps.show_idle then
        rows[#rows + 1] = { n = n, idx = i, p = p, d = d, sat = sat, e = e, cap = cap, tte = tte, idle = is_idle,
          bad = (sat ~= nil and sat < 0.995) or (tte ~= nil and tte < 600) }
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.idle ~= b.idle then return b.idle end
    if a.bad ~= b.bad then return a.bad end
    if a.d ~= b.d then return a.d > b.d end
    return a.n.key < b.n.key
  end)
  return rows, idle
end

-- The Power tab's graphs: the top building types of the selected network (or all), or the
-- one picked in a group list; the net graph is production minus demand.
function PW.graphs_refresh(player, st)
  local ps = power_state(st)
  local key = ps.sel or PW.ALL
  local ckey = PW.pg_key(st, player) .. "|" .. tostring(ps.scan_started)
  local top = { producers = {}, consumers = {} }
  local now = game.tick
  local cache = st.pw_top
  if cache and cache.key == ckey and now - cache.t < 600 then
    top = cache.top
  else
    local sums = { producers = {}, consumers = {} }
    for _, n in ipairs(ps.nets or {}) do
      if n.net.valid and (key == PW.ALL or n.key == key) then
        pcall(function()
          local stats = n.net.statistics
          for _, nm in ipairs(n.prod_names or {}) do sums.producers[nm] = (sums.producers[nm] or 0) + PW.flow_w(stats, nm, "output") end
          for _, nm in ipairs(n.cons_names or {}) do sums.consumers[nm] = (sums.consumers[nm] or 0) + PW.flow_w(stats, nm, "input") end
        end)
      end
    end
    for what, list in pairs(sums) do
      local arr = {}
      for nm, w in pairs(list) do if w > 0 then arr[#arr + 1] = { nm, w } end end
      table.sort(arr, function(a, b) return a[2] > b[2] end)
      local max = what == "producers" and PW.GRAPH_LINES.production or PW.GRAPH_LINES.consumption
      for i = 1, math.min(max, #arr) do top[what][i] = arr[i][1] end
      table.sort(top[what])
    end
    st.pw_top = { key = ckey, t = now, top = top }
  end
  -- a building picked in a group list belongs to that planet and network
  if st.pg_gsel_key ~= PW.pg_key(st, player) then st.pg_gsel, st.pg_gsel_key = nil, PW.pg_key(st, player) end
  local pick = st.pg_gsel or {}
  for _, gdef in ipairs(PW.GRAPHS) do
    local g = st.graphs[gdef.slot]
    if g then
      local names, sig
      if gdef.key == "net" then
        sig = "pwpd|" .. PW.pg_key(st, player)
      else
        local what = gdef.key == "production" and "producers" or "consumers"
        names = pick[what] and { pick[what] } or top[what]
        sig = "pw" .. gdef.key .. "|" .. PW.pg_key(st, player) .. "|" .. table.concat(names, ",")
      end
      if g.sig ~= sig then
        local descs = {}
        if names then
          for _, nm in ipairs(names) do
            descs[#descs + 1] = { custom = true, bkey = sig .. "|" .. nm, key = sig .. "|" .. nm, net_key = key, field = gdef.field,
              ename = nm, sprite = pick_sprite("entity/" .. nm, "item/" .. nm, "utility/questionmark") }
          end
        else
          -- production vs demand, from the networks' own history
          descs[1] = { custom = true, pwhist = true, pl = true, bkey = sig, key = sig .. "|p", net_key = key, field = 1,
            color = PW.PD_COLORS.production, sprite = pick_sprite("item/steam-engine", "item/small-electric-pole") }
          descs[2] = { custom = true, pwhist = true, pl = true, bkey = sig, key = sig .. "|d", net_key = key, field = 2,
            color = PW.PD_COLORS.demand, sprite = pick_sprite("item/assembling-machine-1", "item/small-lamp", "item/small-electric-pole") }
        end
        g.descs, g.sig, g.dirty, g.panel = descs, sig, true, gdef.panel
        if not names then
          g.signed = false
          g.brownout = true
        end
      end
    end
  end
end

local function power_refresh(player, st)
  local pv = st.power_view
  if not (pv and pv.table and pv.table.valid) then return end
  if not pv.head then
    -- window built by an older version of the mod: rebuild it
    st.power_view = nil
    build_window(player)
    return
  end
  local ps = power_state(st)
  if ps.pending_sel and not ps.scan then
    -- opened from the network window: select that network once the scan found it
    local k = ps.pending_sel
    ps.pending_sel = nil
    if find_net(ps, k) and ps.sel ~= k then
      ps.sel = k
      st.power_view = nil
      build_window(player)
      return
    end
  end
  if ps.sel and not find_net(ps, ps.sel) and not ps.scan then ps.sel = nil end
  local rows, idle = power_rows(st)
  PW.graphs(player, st)
  -- networks: only with more than one
  local many = #rows > 1
  if pv.netsp.visible ~= many or (PW.storm(player, st).on or false) ~= pv.storm then
    -- the lists' height depends on it
    st.power_view = nil
    build_window(player)
    return
  end
  -- the storage columns only when some network has accumulators
  local acc = false
  for _, r in ipairs(rows) do if r.cap > 0 then acc = true end end
  if pv.acc ~= acc and pv.nethead and pv.nethead.valid then
    pv.acc = acc
    local kids = pv.nethead.children
    for i = 5, 7 do if kids[i] then kids[i].visible = acc end end
  end
  local cells = pv.rows
  for i, r in ipairs(rows) do
    local sh = cells[i]
    if not sh then sh = new_power_row(pv.table); cells[i] = sh end
    fill_power_row(player, sh, st, r, r.n.key == ps.sel)
    if sh.acc ~= acc then
      sh.acc = acc
      for _, el in ipairs({ sh.le, sh.fill.parent, sh.lt }) do if el.valid then el.visible = acc end end
    end
  end
  for i = #cells, #rows + 1, -1 do
    if cells[i].el.valid then cells[i].el.destroy() end
    cells[i] = nil
  end
  if pv.status and pv.status.valid then
    local scanning = ps.scan ~= nil
    local skey = tostring(scanning) .. "|" .. #rows .. "|" .. idle .. "|" .. tostring(ps.show_idle)
    if pv.skey ~= skey then
      pv.skey = skey
      pv.status.caption = scanning and { "production-plus.power-scanning" }
        or { "production-plus.power-count", #rows - (ps.show_idle and idle or 0) }
      if pv.idle and pv.idle.valid then
        pv.idle.visible = idle > 0
        pv.idle.caption = ps.show_idle and { "production-plus.power-idle-hide", idle } or { "production-plus.power-idle-show", idle }
      end
    end
  end
  PW.fill(player, st)
end

-- Map button: centre and zoom on the network, outline it for 10 s (only for you).
local function show_net_on_map(player, st, key)
  local ps = power_state(st)
  local n = find_net(ps, key)
  if not (n and n.x1) then return end
  local surface = game.surfaces[n.surface]
  pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { n.cx, n.cy }, surface = surface }
  end)
  pcall(function()
    local res = player.display_resolution
    local w, h = (n.x2 - n.x1) + 40, (n.y2 - n.y1) + 40
    local z = math.min(res.width / (32 * w), res.height / (32 * h))
    GB.ZL.zoom(player, math.max(0.05, math.min(1, z)))
  end)
  local color = { 1, 0.78, 0.35 }
  local lt, rb = { n.x1 - 3, n.y1 - 3 }, { n.x2 + 3, n.y2 + 3 }
  for _, mode in ipairs({ "game", "chart" }) do
    pcall(function()
      rendering.draw_rectangle { color = color, width = 4, filled = false, left_top = lt, right_bottom = rb,
        surface = surface, players = { player }, time_to_live = 600, render_mode = mode }
      rendering.draw_text { text = net_label(player, ps, n), color = color, target = { n.x1 - 3, n.y1 - 6 },
        scale = 4, surface = surface, players = { player }, time_to_live = 600, render_mode = mode, scale_with_zoom = true }
    end)
  end
end

-- Producer / consumer buttons: find that network's producers (or consumers) in its area,
-- group them into clusters, outline every cluster for 10 s and centre on one.
-- Clicking the same button again moves to the next cluster. Runs only on click.

-- Power groups, in three steps so the Power tab can spread the work over ticks:
-- PW.grp_find (the buildings), PW.grp_add (one building), PW.grp_finish (the groups).
-- A group is a block of similar buildings (the same fast-replace group, e.g. assembling
-- machines 1-3) within PW.GROUP_CELL of each other. Inserters, loaders and buildings under
-- PW.MIN_W at full load never form groups. Each group knows what it draws now (its working
-- buildings) and what it could draw (all of them).
function PW.grp_find(force, n, what)
  local names = {}
  for _, name in ipairs((what == "producers" and n.prod_names or n.cons_names) or {}) do
    if prototypes.entity[name] then names[#names + 1] = name end
  end
  local surface = game.surfaces[n.surface]
  if #names == 0 or not n.x1 or not surface then return {} end
  return surface.find_entities_filtered {
    area = { { n.x1 - 16, n.y1 - 16 }, { n.x2 + 16, n.y2 + 16 } }, name = names, force = force,
  }
end

function PW.grp_new(n, what)
  return { what = what, subs = n.subs or {}, base = {}, cells = {} }
end

function PW.grp_add(acc, e)
  if not e.valid then return end
  local id = e.electric_network_id
  if not (id and acc.subs[id]) then return end
  local proto = e.prototype
  if PW.NO_GROUP[proto.type] or e.name:find("loader", 1, true) then return end
  local what = acc.what
  local q = e.quality and e.quality.name or "normal"
  local bk = e.name .. "/" .. q
  local w = acc.base[bk]
  if w == nil then
    w = 0
    pcall(function()
      if what == "producers" then w = (proto.get_max_energy_production(q) or 0) * 60
      else w = (proto.get_max_energy_usage(q) or 0) * 60 end
    end)
    acc.base[bk] = w
  end
  if w < PW.MIN_W then return end
  local S = defines.entity_status
  if what ~= "producers" then
    local ok, bonus = pcall(function() return e.consumption_bonus end)
    if ok and bonus then w = w * math.max(0.2, 1 + bonus) end
  end
  local now = 0
  if what == "producers" then
    local ok, g = pcall(function() return e.energy_generated_last_tick end)
    if ok and g then now = g * 60
    elseif e.status == S.working then now = w end
  elseif e.status == S.working then
    now = w
  end
  local sim = proto.fast_replaceable_group
  if not sim or sim == "" then sim = e.name end
  local CELL = PW.GROUP_CELL
  local cx, cy = math.floor(e.position.x / CELL), math.floor(e.position.y / CELL)
  local k = sim .. "@" .. cx .. "," .. cy
  local c = acc.cells[k]
  if not c then c = { x = cx, y = cy, sim = sim, list = {} }; acc.cells[k] = c end
  c.list[#c.list + 1] = { bb = e.bounding_box, name = e.name, w = w, now = now }
end

-- flood-fill touching cells of the same kind into groups
function PW.grp_finish(acc)
  local cells = acc.cells
  local clusters, seen = {}, {}
  for k, c in pairs(cells) do
    if not seen[k] then
      local cl = { count = 0, names = {}, run = 0, pw_now = 0, pw_max = 0, by = {} }
      local stack = { c }
      seen[k] = true
      while #stack > 0 do
        local cur = table.remove(stack)
        for _, it in ipairs(cur.list) do
          cl.count = cl.count + 1
          cl.names[it.name] = (cl.names[it.name] or 0) + 1
          cl.by[it.name] = (cl.by[it.name] or 0) + it.w
          cl.pw_max = cl.pw_max + it.w
          cl.pw_now = cl.pw_now + it.now
          if it.now > 0 then cl.run = cl.run + 1 end
          local lt, rb = it.bb.left_top, it.bb.right_bottom
          if not cl.x1 then
            cl.x1, cl.y1, cl.x2, cl.y2 = lt.x, lt.y, rb.x, rb.y
          else
            cl.x1, cl.y1 = math.min(cl.x1, lt.x), math.min(cl.y1, lt.y)
            cl.x2, cl.y2 = math.max(cl.x2, rb.x), math.max(cl.y2, rb.y)
          end
        end
        for dx = -1, 1 do
          for dy = -1, 1 do
            local nk = cur.sim .. "@" .. (cur.x + dx) .. "," .. (cur.y + dy)
            if cells[nk] and not seen[nk] then
              seen[nk] = true
              stack[#stack + 1] = cells[nk]
            end
          end
        end
      end
      -- idle: fewer than PW.ACTIVE_SHARE of its buildings working
      cl.idle = cl.run < cl.count * PW.ACTIVE_SHARE
      clusters[#clusters + 1] = cl
    end
  end
  return clusters
end

local function find_clusters(player, n, what)
  local acc = PW.grp_new(n, what)
  for _, e in ipairs(PW.grp_find(player.force, n, what)) do PW.grp_add(acc, e) end
  return PW.grp_finish(acc)
end

local function show_cluster_on_map(player, st, key, what)
  local ps = power_state(st)
  local n = find_net(ps, key)
  if not n then return end
  local clusters = find_clusters(player, n, what)
  if #clusters == 0 then
    player.print { "production-plus.net-none-found", { "production-plus.net-" .. what } }
    return
  end
  local surface = game.surfaces[n.surface]
  local groups = GR.ov_power_groups(player, st, { power = ps }, surface, what)
  GR.ov_from_window(player, st, what, surface, groups, function(g) return g.net == n.net end)
end

local POWER_COLS = {
  { key = "network", width = PW.NAME, align = "left" },
  { key = "power-production", width = PW.NUM },
  { key = "power-demand", width = PW.NUM },
  { key = "power-satisfaction", width = PW.SAT },
  { key = "power-stored", width = PW.STORE },
  { key = "power-charge", width = PW.CHARGE, align = "center" },
  { key = "power-empty-in", width = PW.EMPTY },
}

-- Power tab: producer and consumer groups, gathered a few hundred buildings per tick.
-- Which groups the tab shows: planet (or all planets) and network. A planet switch makes
-- them stale at once; a rescan of the same planet only refreshes them in the background.
function PW.pg_key(st, player)
  local ps = power_state(st)
  return PW.where(st, player) .. "|" .. (ps.sel or PW.ALL)
end

-- The planet the Power tab shows ("all" for every planet).
function PW.where(st, player)
  if st.surface == UNIVERSE then return UNIVERSE end
  return st.surface or (player and player.valid and player.surface and player.surface.name) or ""
end

function PW.pg_start(player, st)
  local ps = power_state(st)
  local tasks = {}
  for _, n in ipairs(ps.nets or {}) do
    if n.net and n.net.valid and (not ps.sel or n.key == ps.sel) then
      for _, what in ipairs({ "producers", "consumers" }) do
        tasks[#tasks + 1] = { n = n, what = what, i = 0 }
      end
    end
  end
  local old = st.pg
  st.pg = { key = PW.pg_key(st, player), gen = ps.scan_started, tasks = tasks, ti = 1, ver = (old and old.ver or 0) + 1,
    res = old and old.key == PW.pg_key(st, player) and old.res or nil, busy = true }
end

function PW.pg_step(player, st)
  local pg = st.pg
  local gen = power_state(st).scan_started
  if not pg or pg.key ~= PW.pg_key(st, player) or pg.gen ~= gen or (not pg.busy and game.tick - (pg.t or 0) > PW.PG_TTL) then
    if st.power_view and st.power_view.pg then PW.pg_start(player, st) end
    return
  end
  if not pg.busy then return end
  local budget = PW.PG_BUDGET
  while budget > 0 do
    local task = pg.tasks[pg.ti]
    if not task then
      -- done: label the groups and keep them
      local res = { producers = {}, consumers = {} }
      for _, tk in ipairs(pg.tasks) do
        if tk.acc then
          local cls = PW.grp_finish(tk.acc)
          GR.power_label(tk.n, cls, tk.what)
          for _, cl in ipairs(cls) do cl.surface = tk.n.surface; res[tk.what][#res[tk.what] + 1] = cl end
        end
      end
      pg.res, pg.tasks, pg.busy, pg.t, pg.ver = res, {}, false, game.tick, pg.ver + 1
      return
    end
    if not task.found then
      if task.n.net.valid then task.found = PW.grp_find(player.force, task.n, task.what) else task.found = {} end
      task.acc = PW.grp_new(task.n, task.what)
      budget = budget - 50
    else
      local last = math.min(#task.found, task.i + budget)
      for k = task.i + 1, last do PW.grp_add(task.acc, task.found[k]) end
      budget = budget - (last - task.i)
      task.i = last
      if task.i >= #task.found then
        task.found = {}
        task.i = 0
        pg.ti = pg.ti + 1
      end
    end
  end
end

function PW.pg_build(f, player, st, height)
  local row = f.add { type = "flow", direction = "horizontal" }
  row.style.horizontal_spacing = 8
  row.style.padding = 4
  local w = math.floor((TG.TABLE_W - 24) / 2)
  local out = {}
  for _, what in ipairs({ "producers", "consumers" }) do
    local col = row.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
    col.style.width = w
    col.style.height = height - 12
    col.style.padding = 6
    local head = col.add { type = "flow", direction = "horizontal" }
    head.style.vertical_align = "center"
    head.add { type = "label", style = "caption_label", caption = { "production-plus.pg-title-" .. what } }
    local note = head.add { type = "label" }
    note.style.font_color = CLR.LABEL
    local push = head.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    local fields = GR.ov_pmin(head, player, what, nil)
    local sp = col.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
    sp.style.horizontally_stretchable = true
    sp.style.vertically_stretchable = true
    local t = sp.add { type = "table", column_count = 1 }
    t.style.vertical_spacing = 2
    out[what] = { note = note, table = t, fields = fields, w = w, rows = {}, col = col }
  end
  return out
end

function PW.pg_fill(player, st)
  local pv = st.power_view
  local views = pv and pv.pg
  if not views then return end
  local pg = st.pg
  local ready = pg and pg.res and pg.key == PW.pg_key(st, player)
  for _, what in ipairs({ "producers", "consumers" }) do
    local v = views[what]
    if v and v.table.valid then
      local sig = table.concat({ ready and pg.ver or -1, PW.show_min(player, what),
        PW.show_max(player, what), tostring(st.gr_all) }, "|")
      if v.sig ~= sig then
        v.sig = sig
        local t = v.table
        t.clear()
        if not ready then
          v.note.caption = { "production-plus.pg-scanning" }
        else
          local groups = GR.power_pick(player, st, pg.res[what], what, true)
          v.note.caption = { "production-plus.pg-note", #groups, groups.hidden or 0 }
          local m = { surface = player.surface.name, power = true }
          v.rows = {}
          local sel = st.pg_gsel and st.pg_gsel[what]
          for i, g in ipairs(groups) do
            m.surface = g.surface or m.surface
            local tags = { pp = "pg_pick", what = what, i = i }
            local on = sel ~= nil and sel == g.main
            local fr = t.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tags,
              tooltip = { "production-plus.pg-row-tooltip" } }
            fr.style.width = v.w - 36
            local row = fr.add { type = "flow", direction = "horizontal", tags = tags }
            row.style.vertical_align = "center"
            row.style.left_padding = 4
            local cap = { g.idle and "production-plus.pg-row-idle" or "production-plus.pg-row", g.label or "", g.count or 0,
              fmt_power(GR.power_of(g)) }
            local l = row.add { type = "label", caption = cap, tags = tags }
            l.style.width = v.w - 176
            local d = row.add { type = "label", caption = GR.dist_caption(player, m, g), tags = tags }
            d.style.width = 64
            d.style.horizontal_align = "right"
            local cb = row.add { type = "checkbox", state = not g.off, tags = { pp = "pg_vis", what = what, i = i, key = PW.gkey(g, what) },
              tooltip = { "production-plus.pg-vis-tooltip" } }
            cb.style.right_margin = 4
            row.add { type = "sprite-button", style = "mini_button", sprite = "utility/map",
              tags = { pp = "pg_map", what = what, i = i }, tooltip = { "production-plus.pg-map-tooltip" } }
            v.rows[i] = { frame = fr, name = l, dist = d, main = g.main, idle = g.idle or g.off }
            PW.pg_paint(v.rows[i], on)
          end
          if #groups == 0 then
            local l = t.add { type = "label", caption = { "production-plus.pg-none" } }
            l.style.font_color = CLR.LABEL
          end
        end
      end
    end
  end
end

function PW.pg_paint(r, on)
  if not (r.frame and r.frame.valid) then return end
  r.frame.style = on and "pp_cell_selected" or "pp_row"
  r.name.style.font_color = on and CLR.SELECTED_TEXT or (r.idle and CLR.LABEL or CLR.WHITE)
  r.dist.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
end

-- Click on a group row: graph that building type alone (again: all); a quick second click opens the map.
function PW.pg_click(player, st, what, i)
  local c = st.pg_click
  if c and c.what == what and c.i == i and game.tick - c.t <= PW.DCLICK then
    st.pg_click = nil
    PW.pg_open(player, st, what, i)
    return
  end
  st.pg_click = { what = what, i = i, t = game.tick }
  local v = st.power_view and st.power_view.pg and st.power_view.pg[what]
  local r = v and v.rows[i]
  if not r then return end
  st.pg_gsel = st.pg_gsel or {}
  local first = st.pg_gsel[what] ~= r.main
  st.pg_gsel[what] = first and r.main or nil
  for _, rr in ipairs(v.rows) do PW.pg_paint(rr, first and rr == r) end
  PW.graphs_refresh(player, st)
end

-- Map button on a group row: open the map there, with the overlay stepping through the list.
function PW.pg_open(player, st, what, i)
  local pg = st.pg
  if not (pg and pg.res) then return end
  local groups = GR.power_pick(player, st, pg.res[what], what, true)
  local g = groups[i]
  local surface = g and game.surfaces[g.surface or ""]
  if not surface then return end
  pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { (g.x1 + g.x2) / 2, (g.y1 + g.y2) / 2 }, surface = surface }
  end)
  if st.gr_map then GR.finish(player, st) end
  GR.ov_show(player, st, what, surface, groups)
  if st.gr_map then GR.pick(player, st, i, "fit") end
end

---------------------------------------------------------------------------
-- Power tab (0.4.0): banner, three headline bars, three graphs (A: production vs demand with
-- peak and capacity, B: production by generator, D: reserve over time), the networks (only
-- when there's more than one), producers by type and what changed in demand.
---------------------------------------------------------------------------

PW.TOP = 15                  -- rows shown in each list until "show all"
PW.RES_EVERY = 600           -- ticks between reserve measurements (boiler fuel, accumulators)

-- Generating capacity: what the selected networks' generators could give at full output.
function PW.capacity(player, st)
  local pg = st.pg
  if not (pg and pg.res and pg.key == PW.pg_key(st, player)) then return nil end
  -- steam engines and turbines can only give what the boilers and heat exchangers steam them
  local other, steam = 0, 0
  for _, cl in ipairs(pg.res.producers or {}) do
    for nm, w in pairs(cl.by or {}) do
      if PW.steam_gen(nm) then steam = steam + w else other = other + w end
    end
  end
  local sup = PW.reserve(player, st).steam or 0
  -- steam from somewhere the boilers don't account for (more given than they can make): no cap
  local now = 0
  local ty = st.pw_types
  for _, x in ipairs(ty and ty.producers or {}) do if PW.steam_gen(x.name) then now = now + x.now end end
  if sup < now * 0.98 then sup = 0 end
  local c = other + ((sup > 0) and math.min(steam, sup) or steam)
  return c > 0 and c or nil, steam > sup and sup > 0
end

-- A generator that runs on steam (steam engines, turbines; not fluid-burning generators).
PW.STEAM = {}
function PW.steam_gen(nm)
  local v = PW.STEAM[nm]
  if v == nil then
    v = false
    pcall(function()
      local p = prototypes.entity[nm]
      if p and p.type == "generator" then
        for _, fb in ipairs(p.fluidbox_prototypes or {}) do
          if fb.filter and fb.filter.name == "steam" then v = true end
        end
      end
    end)
    PW.STEAM[nm] = v
  end
  return v
end

-- Reserve: accumulator charge (when there are accumulators), else how long the fuel in your
-- boilers, heating towers and reactors lasts at their draw now. Cached for PW.RES_EVERY.
function PW.reserve(player, st)
  local ps = power_state(st)
  local where = PW.pg_key(st, player)
  local c = st.pw_res
  if c and c.key == where and game.tick - c.t < PW.RES_EVERY then return c end
  local out = { key = where, t = game.tick, e = 0, cap = 0, fuel = 0, draw = 0 }
  for _, n in ipairs(ps.nets or {}) do
    if n.net.valid and (not ps.sel or n.key == ps.sel) then
      local _, _, _, e, cap = power_values(n)
      out.e, out.cap = out.e + (e or 0), out.cap + (cap or 0)
    end
  end
  -- boilers and heat exchangers: the steam they can make (caps steam generators' capacity),
  -- and with no accumulators the fuel in them and in logistic storage
  out.steam, out.store, out.fnames = 0, 0, {}
  local maxw = {}
  for _, s in ipairs(power_surfaces(player, st)) do
    pcall(function()
      for _, b in ipairs(s.find_entities_filtered { type = { "boiler", "reactor" }, force = player.force }) do
        local q = b.quality and b.quality.name or "normal"
        local mk = b.name .. "/" .. q
        local w = maxw[mk]
        if not w then
          w = 0
          pcall(function() w = b.prototype.get_max_energy_usage(q) * 60 end)
          maxw[mk] = w
        end
        if b.type == "boiler" then out.steam = out.steam + w end
        local burner = b.burner
        if burner and out.cap <= 0 then
          local j = burner.remaining_burning_fuel or 0
          pcall(function()
            local cb = burner.currently_burning
            local nm = cb and (type(cb.name) == "table" and cb.name.name or cb.name)
            if nm then out.fnames[nm] = true end
          end)
          local inv = burner.inventory
          if inv then
            for k = 1, #inv do
              local stk = inv[k]
              if stk.valid_for_read then
                j = j + stk.count * (stk.prototype.fuel_value or 0)
                if stk.name then out.fnames[stk.name] = true end
              end
            end
          end
          out.fuel = out.fuel + j
          if b.status == defines.entity_status.working then out.draw = out.draw + w end
        end
      end
    end)
    -- the same fuels in logistic storage
    if out.cap <= 0 and next(out.fnames) then
      pcall(function()
        for _, net in ipairs(player.force.logistic_networks[s.name] or {}) do
          for nm in pairs(out.fnames) do
            local it = prototypes.item[nm]
            if it then out.store = out.store + net.get_item_count(nm) * (it.fuel_value or 0) end
          end
        end
      end)
    end
  end
  out.secs = out.draw > 0 and (out.fuel + out.store) / out.draw or nil
  st.pw_res = out
  return out
end

-- The reserve as one number for the graph: charge in % with accumulators, else fuel in minutes.
function PW.reserve_value(r)
  if r.cap > 0 then return r.e / r.cap * 100 end
  if r.secs then return r.secs / 60 end
  return nil
end

-- Recorded every EV.EVERY ticks for each planet whose Power tab was opened, so the reserve
-- graph has history (like evolution).
function PW.record(tick)
  storage.pwr = storage.pwr or {}
  for _, p in pairs(game.connected_players) do
    local st = storage.players and storage.players[p.index]
    if st and st.power and st.power.nets and next(st.power.nets) and st.pw_res then
      local r = PW.reserve(p, st)
      local key = r.key
      local v = PW.reserve_value(r)
      if v then
        local rec = storage.pwr[key]
        if not rec then rec = {}; storage.pwr[key] = rec end
        rec.kind = r.cap > 0 and "acc" or "fuel"
        for _, sk in ipairs(EV.SCALES) do
          local t = TICKS_PER_SAMPLE[sk]
          if tick % t == 0 then
            local ring = rec[sk]
            if not ring then ring = {}; rec[sk] = ring end
            local m = tick / t
            ring[m] = v
            ring[m - EV.KEEP] = nil
          end
        end
      end
    end
  end
end

-- Per building type, the networks' statistics now (W) and at the start of the time range,
-- with how many there are. Cached for 5 s.
function PW.types(player, st)
  local ps = power_state(st)
  local key = PW.pg_key(st, player) .. "|" .. tostring(ps.scan_started) .. "|" .. graph_key(st)
  local c = st.pw_types
  if c and c.key == key and game.tick - c.t < 300 then return c end
  local idx = defines.flow_precision_index[graph_key(st)]
  local out = { key = key, t = game.tick, producers = {}, consumers = {}, ptot = 0, ctot = 0 }
  local acc = { producers = {}, consumers = {} }
  for _, n in ipairs(ps.nets or {}) do
    if n.net.valid and (not ps.sel or n.key == ps.sel) then
      pcall(function()
        local stats = n.net.statistics
        for what, list in pairs({ producers = n.prod_names or {}, consumers = n.cons_names or {} }) do
          local cat = what == "producers" and "output" or "input"
          for _, nm in ipairs(list) do
            local x = acc[what][nm] or { name = nm, now = 0, old = 0 }
            acc[what][nm] = x
            x.now = x.now + PW.flow_w(stats, nm, cat)
            -- start of the range: the oldest few samples
            local o = 0
            for i = SAMPLES - 9, SAMPLES do
              o = o + stats.get_flow_count { name = nm, category = cat, precision_index = idx, sample_index = i, count = false } * 60
            end
            x.old = x.old + o / 10
          end
        end
      end)
    end
  end
  local surfaces = power_surfaces(player, st)
  for what, list in pairs(acc) do
    for nm, x in pairs(list) do
      if x.now > 1 or x.old > 1 then
        x.delta = x.now - x.old
        x.n = 0
        for _, s in ipairs(surfaces) do
          pcall(function() x.n = x.n + s.count_entities_filtered { name = nm, force = player.force } end)
        end
        out[what][#out[what] + 1] = x
        if what == "producers" then out.ptot = out.ptot + x.now else out.ctot = out.ctot + x.now end
      end
    end
  end
  table.sort(out.producers, function(a, b) return a.now > b.now end)
  -- accumulators: storage, with what goes in and out now
  out.acc = {}
  local am = {}
  for _, n in ipairs(ps.nets or {}) do
    if n.net.valid and (not ps.sel or n.key == ps.sel) then
      pcall(function()
        local stats = n.net.statistics
        for _, nm in ipairs(n.acc_names or {}) do
          local x = am[nm]
          if not x then x = { name = nm, inw = 0, outw = 0, n = 0 }; am[nm] = x; out.acc[#out.acc + 1] = x end
          x.inw = x.inw + PW.flow_w(stats, nm, "input")
          x.outw = x.outw + PW.flow_w(stats, nm, "output")
        end
      end)
    end
  end
  for _, x in ipairs(out.acc) do
    for _, s in ipairs(surfaces) do
      pcall(function() x.n = x.n + s.count_entities_filtered { name = x.name, force = player.force } end)
    end
  end
  table.sort(out.consumers, function(a, b)
    local da, db = math.abs(a.delta), math.abs(b.delta)
    if math.abs(da - db) > 1 then return da > db end
    return a.now > b.now
  end)
  st.pw_types = out
  return out
end

-- Groups of one building type (from the gathered power groups), for the tooltip and the map.
function PW.type_groups(player, st, what, name)
  local pg = st.pg
  local out = {}
  if not (pg and pg.res and pg.key == PW.pg_key(st, player)) then return out end
  for _, g in ipairs(pg.res[what] or {}) do
    if g.names and g.names[name] then out[#out + 1] = g end
  end
  table.sort(out, function(a, b) return (a.pw_now or 0) > (b.pw_now or 0) end)
  return out
end

-- Storm power (Fulgora): when lightning makes most of the power, the page asks "do I make it
-- to the next storm?". Read from the last hour of the networks' statistics, cached 5 s.
PW.STORM_KEY = "one_hour"
function PW.storm(player, st)
  local ps = power_state(st)
  local where = PW.pg_key(st, player) .. "|" .. tostring(ps.scan_started)
  local c = st.pw_storm
  if c and c.key == where and game.tick - c.t < 300 then return c end
  local out = { key = where, t = game.tick, cycles = {}, types = {} }
  st.pw_storm = out
  local nets = PW.sel_nets(st)
  local idx = defines.flow_precision_index[PW.STORM_KEY]
  local dt = TICKS_PER_SAMPLE[PW.STORM_KEY]
  local L, G, A = {}, {}, {}
  for i = 1, SAMPLES do L[i], G[i], A[i] = 0, 0, 0 end
  local any = false
  for _, nn in ipairs(nets) do
    pcall(function()
      local stats = nn.net.statistics
      for _, nm in ipairs(nn.prod_names or {}) do
        local p = prototypes.entity[nm]
        local light = p and p.type == "lightning-attractor"
        if light then any = true end
        local T = light and L or G
        local x = light and (out.types[nm] or { sum = 0, peak = 0 })
        if x then out.types[nm] = x end
        for i = 1, SAMPLES do
          local v = stats.get_flow_count { name = nm, category = "output", precision_index = idx, sample_index = i, count = false } * 60
          T[i] = T[i] + v
          if x then
            x.sum = x.sum + v
            if i <= 30 and v > x.peak then x.peak = v end   -- peak of the last few minutes (the last storm)
          end
        end
      end
      for _, nm in ipairs(nn.acc_names or {}) do
        for i = 1, SAMPLES do
          A[i] = A[i] + (stats.get_flow_count { name = nm, category = "output", precision_index = idx, sample_index = i, count = false }
            - stats.get_flow_count { name = nm, category = "input", precision_index = idx, sample_index = i, count = false }) * 60
        end
      end
    end)
  end
  if not any then return out end
  local lsum, gsum, peak = 0, 0, 0
  for i = 1, SAMPLES do
    lsum, gsum = lsum + L[i], gsum + G[i]
    if L[i] > peak then peak = L[i] end
  end
  out.on = lsum > gsum and peak > 0
  if not out.on then return out end
  out.avg = lsum / SAMPLES
  -- storms: lightning above a quarter of its peak; oldest first
  local thr = peak * 0.25
  local storms, cur = {}, nil
  for i = SAMPLES, 1, -1 do
    if L[i] > thr then
      if not cur then cur = { s = i, peak = 0 }; storms[#storms + 1] = cur end
      cur.e = i
      if L[i] > cur.peak then cur.peak = L[i] end
    else
      cur = nil
    end
  end
  out.now = L[1] > thr
  local last = storms[#storms]
  out.last_peak = last and last.peak
  -- cycles: one storm's start to the next; collected (lightning) against used (demand)
  local js = dt / 60   -- seconds per sample
  for k = 1, #storms - 1 do
    local a, b = storms[k].s, storms[k + 1].s
    local got, used = 0, 0
    for i = a, b + 1, -1 do
      got = got + L[i] * js
      used = used + math.max(0, L[i] + G[i] + A[i]) * js
    end
    out.cycles[#out.cycles + 1] = { got = got, used = used, len = (a - b) * dt }
  end
  local n = #out.cycles
  if n > 0 then
    local tot = 0
    for _, cy in ipairs(out.cycles) do tot = tot + cy.len end
    out.period = tot / n
    out.last = out.cycles[n]
  end
  if last and out.period and not out.now then
    out.next = math.max(0, out.period - (last.s - 0.5) * dt)   -- ticks until the next storm
  end
  -- used since the last storm ended
  if last and not out.now then
    local u = 0
    for i = last.e - 1, 1, -1 do u = u + math.max(0, L[i] + G[i] + A[i]) * js end
    out.since = u
  end
  return out
end

function PW.build(parent, player, st)
  local ps = power_state(st)
  if ps.scan_where ~= PW.where(st, player) then
    ps.nets, ps.scan, ps.sel = {}, nil, nil
  end
  if not ps.scan and (not next(ps.nets) or not ps.scan_started or game.tick - ps.scan_started > PW.SCAN_INTERVAL) then
    start_power_scan(player, st)
    if #ps.scan.poles <= PW.POLES_PER_TICK * 2 then
      power_scan_step(st)
      power_scan_step(st)
    end
  end
  local f = parent.add { type = "frame", name = "pp_panel_power", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  f.style.padding = { 4, 8, 8, 8 }
  local W = TG.TABLE_W - 16
  local pv = { rows = {}, sigs = {}, el = {} }
  -- banner (with the idle toggle, the count and rescan on its right)
  local bf = f.add { type = "frame", style = "pp_cell", direction = "horizontal" }
  bf.style.height = 40
  bf.style.horizontally_stretchable = true
  bf.style.padding = { 4, 12 }
  local bn = bf.add { type = "flow", direction = "horizontal" }
  bn.style.vertical_align = "center"
  bn.style.horizontal_spacing = 10
  bn.style.horizontally_stretchable = true
  pv.icon = bn.add { type = "sprite", sprite = pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark") }
  pv.icon.style.size = 24
  pv.icon.style.stretch_image_to_widget_size = true
  pv.head = bn.add { type = "label", caption = { "production-plus.power-scanning" }, tooltip = { "production-plus.pw-head-tooltip" } }
  pv.head.style.font = "heading-2"
  pv.sub = bn.add { type = "label", caption = "" }
  pv.sub.style.font_color = CLR.LABEL
  local push = bn.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  pv.idle = bn.add { type = "label", tags = { pp = "power_idle" }, tooltip = { "production-plus.power-idle-tooltip" } }
  pv.idle.style.font_color = { 0.55, 0.75, 1 }
  pv.idle.visible = false
  pv.status = bn.add { type = "label" }
  pv.status.style.font_color = CLR.COLOR_GREY
  bn.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/refresh", "utility/reset"),
    tooltip = { "production-plus.power-rescan-tooltip" }, tags = { pp = "power_rescan" } }

  local storm = PW.storm(player, st).on or false
  pv.storm = storm
  if storm then
    -- radar forecast strip (drawn by PW.fc_draw on this player's graph slot 7, unused in storm mode)
    local o = graph_origin(player.index, 7)
    local lr = f.add { type = "flow", direction = "horizontal" }
    lr.style.horizontal_spacing = 12
    lr.style.top_margin = 6
    lr.style.left_padding = 6
    local ft = lr.add { type = "label", caption = { "production-plus.pw-fc-title" }, tooltip = { "production-plus.pw-fc-tooltip" } }
    ft.style.font_color = { 1, 0.9, 0.75 }
    local top = lr.add { type = "label", caption = "", tooltip = { "production-plus.pw-fc-tooltip" } }
    local ch = PW.FC_H - 20
    local cam = f.add { type = "camera", position = { o.x + W * PX / 2, o.y + ch * PX / 2 },
      surface_index = graph_surface().index, zoom = camera_zoom(player, st) }
    cam.style.width = W
    cam.style.height = ch
    pv.fc = { cam = cam, w = W, h = ch, o = o, objs = {}, marks = {}, top = top }
    st.pw_fc = pv.fc
  end
  -- three headline bars
  local hb = f.add { type = "flow", direction = "horizontal" }
  hb.style.horizontal_spacing = 8
  hb.style.top_margin = 6
  local bw = math.floor((W - 16) / 3)
  pv.bars = {}
  for _, k in ipairs({ "sat", "cap", "res" }) do
    local fr = hb.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = { "production-plus.pw-bar-" .. k .. "-tooltip" } }
    fr.style.width = bw
    fr.style.padding = { 4, 10 }
    local top = fr.add { type = "flow", direction = "horizontal" }
    local l = top.add { type = "label", caption = { "production-plus.pw-bar-" .. k } }
    l.style.font_color = CLR.LABEL
    local p2 = top.add { type = "empty-widget" }
    p2.style.horizontally_stretchable = true
    local v = top.add { type = "label", caption = "…" }
    v.style.font = "default-bold"
    local b = fr.add { type = "progressbar", value = 0 }
    b.style.width = bw - 20
    b.style.height = 10
    b.style.bar_width = 10
    pv.bars[k] = { title = l, value = v, bar = b, frame = fr }
  end

  -- graphs: A (big), B, D (in storm mode the third is the storm list)
  local gr = f.add { type = "flow", direction = "horizontal" }
  gr.style.horizontal_spacing = 8
  gr.style.top_margin = 6
  -- storm mode: the charge graph needs less width, generation vs demand more
  local wa = math.floor((W - 16) * 0.40)
  local wb = math.floor((W - 16) * 0.38)
  local caps = {}
  for i, def in ipairs({ { slot = 5, key = "a", w = wa }, { slot = 6, key = "b", w = wb }, { slot = 7, key = "d", w = W - 16 - wa - wb } }) do
    local col = gr.add { type = "flow", direction = "vertical" }
    col.style.vertical_spacing = 0
    local ch = col.add { type = "flow", direction = "horizontal" }
    ch.style.horizontal_spacing = 8
    local lk = "production-plus.pw-g-" .. def.key .. (storm and "-storm" or "")
    local cap = ch.add { type = "label", caption = { lk }, tooltip = { lk .. "-tooltip" } }
    cap.style.font_color = { 1, 0.9, 0.75 }
    cap.style.left_padding = 6
    local note = ch.add { type = "label", caption = "", tooltip = { lk .. "-tooltip" } }
    note.style.font_color = CLR.LABEL
    caps[def.key] = note
    if storm and def.key == "d" then
      -- one row per storm cycle: what it collected against what was used until the next
      local fr = col.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
      fr.style.width = def.w
      fr.style.height = GRAPH_H
      fr.style.padding = 6
      pv.cyc = fr
    else
      add_camera(col, player, st, def.slot, (def.key == "d" or (storm and def.key == "a")) and "pwres" or "power", def.w)
      local g = st.graphs[def.slot]
      g.unit = (def.key == "d" or (storm and def.key == "a")) and nil or "W"
      g.labels = true
    end
  end
  pv.gnote = caps

  -- networks: only with more than one
  local shown = #(power_rows(st))
  local header = f.add { type = "flow", direction = "horizontal" }
  header.style.horizontal_spacing = TG.COL_GAP
  header.style.padding = { 6, 0, 2, 4 + TG.ROW_LEFT_PAD }
  header.style.height = 28
  for _, c in ipairs(POWER_COLS) do
    local l = header.add { type = "label", caption = { "production-plus." .. c.key }, style = "caption_label", tooltip = { "production-plus.pw-col-" .. c.key } }
    l.style.width = c.width
    l.style.horizontal_align = c.align or "right"
    l.style.font_color = { 0.85, 0.85, 0.85 }
  end
  local sp = f.add { type = "scroll-pane", style = "pp_table_scroll", vertical_scroll_policy = "auto-and-reserve-space", horizontal_scroll_policy = "never" }
  local nets_h = math.min(3, math.max(1, shown)) * PW.NET_ROW_H + 8
  sp.style.height = nets_h
  sp.style.width = W
  header.visible = shown > 1
  sp.visible = shown > 1
  local t = sp.add { type = "table", column_count = 1 }
  t.style.vertical_spacing = 8
  t.style.horizontally_stretchable = true
  pv.table, pv.netsp, pv.nethead = t, sp, header

  -- producers and consumers
  local used = 40 + 6 + 52 + 6 + 22 + GRAPH_H + (shown > 1 and (28 + nets_h) or 0) + 8 + 12 + (storm and (PW.FC_H + 6) or 0)
  local lh = math.max(160, TG.TABLE_H - used)
  local lr = f.add { type = "flow", direction = "horizontal" }
  lr.style.horizontal_spacing = 8
  lr.style.top_margin = 8
  local lw = math.floor((W - 8) / 2)
  pv.lw = lw
  pv.prod = GB.region(lr, "pw_prod", lw, lh, true)
  pv.cons = GB.region(lr, "pw_cons", W - 8 - lw, lh, true)
  st.power_view = pv
  -- the group gathering (tooltips, map buttons, capacity) still runs in the background
  pv.pg = {}

end

-- The three graphs' series.
function PW.graphs(player, st)
  local ps = power_state(st)
  local key = ps.sel or PW.ALL
  local gen = tostring(ps.scan_started) .. "|" .. (ps.scan and "s" or "d")   -- new data after a scan: new buffers
  local where = PW.pg_key(st, player)
  local types = PW.types(player, st)
  local cap = PW.capacity(player, st)
  -- A: production vs demand, peak demand (dashed), a picked consumer, capacity as a ceiling line
  local storm = st.power_view and st.power_view.storm
  local acc_sig = function(sig)
    return { { custom = true, pwacc = true, bkey = sig, key = sig, field = 1, color = { r = 0.4, g = 0.85, b = 0.45 },
      sprite = pick_sprite("item/accumulator", "utility/questionmark") } }
  end
  if storm then
    -- A: accumulator charge, storms shaded; B: generation vs demand (no accumulators)
    local ga, gb = st.graphs[5], st.graphs[6]
    if ga then
      ga.unit, ga.signed, ga.brownout, ga.storms, ga.stages, ga.ceil, ga.yfix = "%", false, true, true, nil, nil, 100
      local sig = "pwacc|" .. where .. "|" .. gen
      if ga.sig ~= sig then ga.descs, ga.sig, ga.dirty, ga.panel = acc_sig(sig), sig, true, "pwres" end
    end
    if gb then
      gb.signed, gb.brownout, gb.unit = false, false, "W"
      local bk = "pwa|" .. where .. "|" .. gen
      local sig = "pwsb|" .. bk
      if gb.sig ~= sig then
        gb.descs = {
          { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|p", net_key = key, field = 1,
            color = { r = 0.8, g = 0.35, b = 0.9 }, sprite = pick_sprite("entity/lightning-rod", "item/lightning-rod", "item/steam-engine") },
          { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|d", net_key = key, field = 2,
            color = PW.PD_COLORS.demand, sprite = pick_sprite("item/assembling-machine-1", "item/small-lamp", "item/small-electric-pole") },
        }
        gb.sig, gb.dirty, gb.panel = sig, true, "power"
      end
    end
    return
  end
  local ga = st.graphs[5]
  if ga then
    ga.storms, ga.yfix = nil, nil
    local line = st.pw_line
    local sig = "pwa|" .. where .. "|" .. gen .. "|" .. tostring(line)
    ga.signed, ga.brownout = false, true
    if (ga.ceil or 0) ~= (cap or 0) and math.abs((ga.ceil or 0) - (cap or 0)) > (cap or 0) * 0.05 then ga.dirty = true end
    ga.ceil = cap
    ga.stages = cap and { { v = cap, label = { "production-plus.pw-capacity-line", fmt_power(cap) } } } or nil
    if ga.sig ~= sig then
      local bk = "pwa|" .. where .. "|" .. gen
      local descs = {
        { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|p", net_key = key, field = 1,
          color = PW.PD_COLORS.production, sprite = pick_sprite("item/steam-engine", "item/small-electric-pole") },
        { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|d", net_key = key, field = 2,
          color = PW.PD_COLORS.demand, sprite = pick_sprite("item/assembling-machine-1", "item/small-lamp", "item/small-electric-pole") },
        { custom = true, pwhist = true, pl = true, peak = true, dash = true, bkey = bk, key = bk .. "|pk", net_key = key, field = 2,
          color = { r = 0.55, g = 0.75, b = 1 }, sprite = pick_sprite("virtual-signal/up-arrow", "virtual-signal/signal-P", "item/small-lamp") },
      }
      if line then
        descs[4] = { custom = true, pwhist = true, pl = true, ename = line, bkey = bk .. "|" .. line, key = bk .. "|l", net_key = key, field = 2,
          color = { r = 0.85, g = 0.45, b = 0.95 }, sprite = pick_sprite("entity/" .. line, "item/" .. line, "utility/questionmark") }
      end
      ga.descs, ga.sig, ga.dirty, ga.panel = descs, sig, true, "power"
    end
  end
  -- B: production by generator (top 6), from the game's history
  local gb = st.graphs[6]
  if gb then
    local names = {}
    for i = 1, math.min(6, #types.producers) do names[i] = types.producers[i].name end
    table.sort(names)
    local sig = "pwb|" .. where .. "|" .. gen .. "|" .. table.concat(names, ",")
    gb.signed = false
    if gb.sig ~= sig then
      local descs = {}
      for _, nm in ipairs(names) do
        descs[#descs + 1] = { custom = true, pwhist = true, pl = true, ename = nm, bkey = sig .. "|" .. nm, key = sig .. "|" .. nm, net_key = key, field = 1,
          color = LINE_COLORS[KIND.color_slot(st, "pw|" .. nm)], sprite = pick_sprite("entity/" .. nm, "item/" .. nm, "utility/questionmark") }
      end
      gb.descs, gb.sig, gb.dirty, gb.panel = descs, sig, true, "power"
    end
  end
  -- D: reserve (accumulator charge in %, or fuel in minutes)
  local gd = st.graphs[7]
  if gd then
    local r = PW.reserve(player, st)
    local kind = r.cap > 0 and "acc" or "fuel"
    gd.unit = kind == "acc" and "%" or nil
    gd.yfix = kind == "acc" and 100 or nil
    gd.signed = false
    local sig = "pwd|" .. r.key .. "|" .. kind .. "|" .. gen
    if gd.sig ~= sig and kind == "acc" then
      gd.descs, gd.sig, gd.dirty, gd.panel = acc_sig(sig), sig, true, "pwres"
    elseif gd.sig ~= sig then
      gd.descs = { { custom = true, pwres = true, where = r.key, bkey = sig, key = sig, field = 1,
        color = kind == "acc" and { r = 0.4, g = 0.85, b = 0.45 } or { r = 0.95, g = 0.7, b = 0.25 },
        sprite = pick_sprite(kind == "acc" and "item/accumulator" or "item/solid-fuel", "item/coal", "utility/questionmark") } }
      gd.sig, gd.dirty, gd.panel = sig, true, "pwres"
    end
  end
end

-- Radar forecast (storm planets): lightning follows the planet's darkness, so the day/night
-- cycle says exactly when storms come and go. Only shown while a radar on the planet works.
PW.FC_H = 58
PW.FC_STEPS = 120
PW.FC_REDRAW = 600   -- ticks between redraws; in between the strip slides along every tick

-- A working radar (type radar only) of this force on the surface; cached 10 s.
function PW.radar_ok(player, surface)
  storage.pw_radar = storage.pw_radar or {}
  local key = surface.index .. "|" .. player.force.name
  local c = storage.pw_radar[key]
  if c and game.tick - c.t < 600 then return c.ok end
  local ok = false
  pcall(function()
    for _, r in ipairs(surface.find_entities_filtered { type = "radar", force = player.force }) do
      if r.valid and r.status == defines.entity_status.working then ok = true; break end
    end
  end)
  storage.pw_radar[key] = { t = game.tick, ok = ok }
  return ok
end

-- Darkness (0..1) at a point of the day (0 = noon).
function PW.dark(t, p)
  t = t % 1
  if t <= p.dusk or t >= p.dawn then return 0 end
  if t < p.evening then return (t - p.dusk) / math.max(1e-6, p.evening - p.dusk) end
  if t <= p.morning then return 1 end
  return (p.dawn - t) / math.max(1e-6, p.dawn - p.morning)
end

-- The forecast: nil without a planet, { radar = false } without a working radar.
function PW.forecast(player, st, sm, e, cap, d)
  if st.surface == UNIVERSE then return nil end
  local surface = resolve_surface(player, st)
  if not (surface and surface.valid) then return nil end
  if not PW.radar_ok(player, surface) then return { radar = false } end
  local p = {}
  local ok = pcall(function()
    p.t, p.tpd = surface.daytime, surface.ticks_per_day
    p.dusk, p.evening, p.morning, p.dawn = surface.dusk, surface.evening, surface.morning, surface.dawn
    p.still = surface.always_day or surface.freeze_daytime
  end)
  if not ok or not p.tpd or p.tpd <= 0 then return nil end
  local fc = { radar = true, p = p }
  if p.still then fc.still = true; return fc end
  fc.dark = PW.dark(p.t, p)
  fc.now = fc.dark > 0
  local function until_(x) return ((x - p.t) % 1) * p.tpd end
  fc.lasts = (p.dawn - p.dusk) * p.tpd
  if fc.now then fc.ends = until_(p.dawn) else fc.starts = until_(p.dusk) end
  -- what a storm brings: the last few storms on average
  local n, got = 0, 0
  for k = #sm.cycles, math.max(1, #sm.cycles - 4), -1 do n, got = n + 1, got + sm.cycles[k].got end
  fc.expect = n > 0 and got / n or nil
  -- charge ahead: lightning shared out by darkness, your draw taken off, kept within the accumulators
  local night = ((p.evening - p.dusk) / 2 + (p.morning - p.evening) + (p.dawn - p.morning) / 2) * p.tpd / 60   -- s at full darkness
  local k_in = (fc.expect and night > 0) and fc.expect / night or 0
  local H = 2 * p.tpd + PW.FC_REDRAW * 2   -- drawn past the view, so it can slide until the next redraw
  local dt = H / PW.FC_STEPS
  fc.H, fc.steps, fc.charge, fc.darks = H, PW.FC_STEPS, {}, {}
  local c = e
  for i = 0, PW.FC_STEPS do
    local t = p.t + (i * dt) / p.tpd
    local dk = PW.dark(t, p)
    fc.darks[i] = dk
    fc.charge[i] = c
    if not fc.now and fc.starts and i * dt <= fc.starts and c <= 0 and not fc.empty_at then fc.empty_at = i * dt end
    c = math.max(0, math.min(cap, c + (k_in * dk - d) * dt / 60))
  end
  if fc.starts then fc.at_start = math.max(0, e - d * fc.starts / 60) end
  if fc.starts and fc.at_start <= 0 and not fc.empty_at then fc.empty_at = d > 0 and e / d * 60 or nil end
  return fc
end

-- The strip: everything is drawn against game time (x = tick) and the camera slides along
-- with the clock every tick (PW.fc_pan), so it moves smoothly; it's redrawn every
-- PW.FC_REDRAW ticks, or when what it shows changes. Countdowns update with the list.
function PW.fc_draw(player, st, pv, fc, cap)
  local v = pv.fc
  if not (v and v.cam and v.cam.valid) then return end
  local now = game.tick
  local mode = not fc and "planet" or (not fc.radar and "noradar") or (fc.still and "still") or "fc"
  local sig = mode .. "|" .. tostring(cap > 0) .. "|" .. tostring(fc and fc.expect and math.floor(fc.expect / 1e8))
  -- top line (GUI)
  local top, tcol = "", { 0.9, 0.9, 0.9 }
  if mode == "fc" then
    if fc.now then top = { "production-plus.pw-fc-top-now", GB.fmt_dur(fc.ends) }
    elseif fc.empty_at then top, tcol = { "production-plus.pw-fc-top-empty", GB.fmt_dur(fc.empty_at), GB.fmt_dur(fc.starts) }, GB.STATE.bad
    elseif fc.at_start and cap > 0 then top = { "production-plus.pw-fc-top", fmt_energy(fc.at_start), math.floor(fc.at_start / cap * 100 + 0.5) } end
  end
  if v.top and v.top.valid then v.top.caption = top; v.top.style.font_color = tcol end
  -- countdowns on the markers
  for _, m in ipairs(v.marks) do
    if m.obj.valid then m.obj.text = { m.key, GB.fmt_dur(math.max(0, m.t - now)) } end
  end
  if v.sig == sig and v.T0 and now - v.T0 < PW.FC_REDRAW then return end
  v.sig = sig
  for _, o in ipairs(v.objs) do if o.valid then o.destroy() end end
  v.objs, v.marks, v.T0 = {}, {}, nil
  local surface, players = graph_surface(), { player }
  local o, W, Hp = v.o, v.w, v.h
  local function P(x, y) return { o.x + x * PX, o.y + y * PX } end
  local function add(obj) v.objs[#v.objs + 1] = obj; return obj end
  local ttl = PW.FC_REDRAW * 3
  local function text(s, x, y, color, align)
    return add(rendering.draw_text { text = s, surface = surface, players = players, target = P(x, y), color = color or CLR.LABEL,
      scale = 0.75, alignment = align or "left", vertical_alignment = "middle", time_to_live = ttl })
  end
  v.cam.position = { o.x + W * PX / 2, o.y + Hp * PX / 2 }
  if mode ~= "fc" then
    add(rendering.draw_rectangle { color = CLR.GRAPH_BG, filled = true, left_top = P(0, 0), right_bottom = P(W, Hp),
      surface = surface, players = players, time_to_live = ttl })
    local msg = mode == "planet" and "production-plus.pw-fc-planet" or (mode == "noradar" and "production-plus.pw-fc-noradar" or "production-plus.pw-fc-still")
    text({ msg }, W / 2, Hp / 2, mode == "noradar" and GB.STATE.warn or nil, "center")
    return
  end
  -- x for a tick: the view shows two day/night cycles from now
  local x0 = 8
  local kx = (W - 16) / (2 * fc.p.tpd)
  local function X(t) return x0 + (t - now) * kx end
  v.T0, v.kx, v.cx0, v.cy = now, kx, o.x + W * PX / 2, o.y + Hp * PX / 2
  local y0, y1 = 2, Hp - 16
  local xe = X(now + fc.H)
  add(rendering.draw_rectangle { color = CLR.GRAPH_BG, filled = true, left_top = P(-W, 0), right_bottom = P(xe + W, Hp),
    surface = surface, players = players, time_to_live = ttl })
  -- bands: one rectangle per stretch of about the same darkness
  local p = fc.p
  local step = fc.H / 360
  local function dk(t) return PW.dark(p.t + (t - now) / p.tpd, p) end
  local t, last = now, nil
  local seg_t, seg_d = now, dk(now)
  local function flush(t_end, d)
    if d > 0.01 then
      add(rendering.draw_rectangle { color = { r = 0.12 + 0.24 * d, g = 0.1 + 0.1 * d, b = 0.16 + 0.46 * d, a = 1 }, filled = true,
        left_top = P(X(seg_t), y0), right_bottom = P(X(t_end), y1), surface = surface, players = players, time_to_live = ttl })
    end
  end
  for i = 1, 360 do
    t = now + i * step
    local d = dk(t)
    if math.abs(d - seg_d) > 0.06 or (d > 0) ~= (seg_d > 0) or i == 360 then
      flush(t, seg_d)
      seg_t, seg_d = t, d
    end
  end
  -- projected charge
  if cap > 0 then
    local dt = fc.H / fc.steps
    for i = 0, fc.steps - 1 do
      local a, b = fc.charge[i], fc.charge[i + 1]
      local col = b <= 0 and { r = 0.95, g = 0.3, b = 0.28 } or { r = 0.4, g = 0.85, b = 0.45 }
      add(rendering.draw_line { color = col, width = 2, from = P(X(now + i * dt), y1 - (y1 - y0) * a / cap),
        to = P(X(now + (i + 1) * dt), y1 - (y1 - y0) * b / cap), surface = surface, players = players, time_to_live = ttl })
    end
  end
  -- storm starts and ends: exact ticks from the cycle
  local function until_(x) return ((x - p.t) % 1) * p.tpd end
  local first = { { key = "production-plus.pw-fc-start", t = now + until_(p.dusk) }, { key = "production-plus.pw-fc-end", t = now + until_(p.dawn) } }
  for _, m in ipairs(first) do
    for k = 0, 2 do
      local tt = m.t + k * p.tpd
      if tt - now <= fc.H then
        add(rendering.draw_line { color = { r = 0.7, g = 0.7, b = 0.7, a = 0.6 }, width = 1, from = P(X(tt), y0), to = P(X(tt), y1 + 3),
          surface = surface, players = players, time_to_live = ttl })
        local obj = text({ m.key, GB.fmt_dur(math.max(0, tt - now)) }, X(tt), Hp - 7, nil, "center")
        v.marks[#v.marks + 1] = { obj = obj, key = m.key, t = tt }
      end
    end
  end
end

-- Every tick: slide the strip's camera along with the clock.
function PW.fc_pan(pv)
  local v = pv and pv.fc
  if not (v and v.T0 and v.cam and v.cam.valid) then return end
  v.cam.position = { v.cx0 + (game.tick - v.T0) * v.kx * PX, v.cy }
end

-- Storm mode: banner, bars, notes and the storm-cycle list.
function PW.storm_fill(player, st, pv, sm, d, e, ecap, bar)
  local secs = (d > 0 and e > 0) and e / d or nil
  local per = sm.period and sm.period / 60
  local last = sm.last
  local fc = PW.forecast(player, st, sm, e, ecap, d)
  PW.fc_draw(player, st, pv, fc, ecap)
  local radar = fc and fc.radar and not fc.still
  local now = radar and fc.now or (not radar and sm.now)
  local nxt = radar and fc.starts and fc.starts / 60
  local sev = 0
  if now then sev = 0
  elseif not sm.now and e <= 0 and d > 0 then sev = 2
  elseif radar then
    -- by the forecast: red when the charge runs out before the storm, yellow under 20% when it hits
    if fc.empty_at then sev = 2
    elseif fc.at_start and ecap > 0 and fc.at_start < ecap * 0.2 then sev = 1 end
  elseif secs and per and secs < per * 1.5 then sev = 1 end
  local head
  if now then
    head = { "production-plus.pw-h-storm", fmt_power(math.max(0, (sm.last_peak or 0))), ecap > 0 and math.floor(e / ecap * 100 + 0.5) or 0 }
  else
    head = { "production-plus.pw-h-between", fmt_energy(e), secs and GB.fmt_dur(secs * 60) or "—", fmt_power(d) }
  end
  pv.head.caption = head
  pv.head.style.font_color = sev == 2 and GB.STATE.bad or (sev == 1 and GB.STATE.warn or GB.STATE.ok)
  pv.icon.sprite = sev == 0 and pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark")
    or (sev == 1 and pick_sprite("utility/warning_icon", "utility/questionmark") or pick_sprite("utility/danger_icon", "utility/warning_icon"))
  local sub = { "" }
  if now then
    sub[#sub + 1] = radar and { "production-plus.pw-s-storm-ends", GB.fmt_dur(fc.ends) } or { "production-plus.pw-s-storm-now" }
  elseif nxt then
    sub[#sub + 1] = { "production-plus.pw-s-radar", nxt < 5 and { "production-plus.pw-s-next-soon" } or { "production-plus.pw-s-next", GB.fmt_dur(nxt * 60) },
      GB.fmt_dur(fc.lasts), fc.expect and { "production-plus.pw-s-expect", fmt_energy(fc.expect) } or "" }
  end
  if last then sub[#sub + 1] = "  ·  "; sub[#sub + 1] = { "production-plus.pw-s-collected", fmt_energy(last.got) } end
  if sm.since then sub[#sub + 1] = "  ·  "; sub[#sub + 1] = { "production-plus.pw-s-since", fmt_energy(sm.since) } end
  pv.sub.caption = sub
  -- bars: accumulators, how long they last, the last storm against what it had to cover
  local b = pv.bars
  b.sat.title.caption = { "production-plus.pw-bar-res-acc" }
  b.sat.frame.tooltip = { "production-plus.pw-bar-acc-tooltip" }
  bar("sat", ecap > 0 and { "production-plus.pw-of", fmt_energy(e), fmt_energy(ecap) } or { "production-plus.pw-res-none" },
    ecap > 0 and e / ecap or 0, (ecap > 0 and e / ecap < 0.2) and GB.STATE.bad or { 0.4, 0.85, 0.45 })
  b.cap.title.caption = { "production-plus.pw-bar-lasts" }
  b.cap.frame.tooltip = { "production-plus.pw-bar-lasts-tooltip" }
  local full = per and per * 2 or 3600
  bar("cap", secs and GB.fmt_dur(secs * 60) or "—", secs and secs / full or 0,
    sev == 2 and GB.STATE.bad or (sev == 1 and GB.STATE.warn or GB.STATE.ok))
  b.res.title.caption = { "production-plus.pw-bar-cycle" }
  b.res.frame.tooltip = { "production-plus.pw-bar-cycle-tooltip" }
  if last then
    local dv = last.got - last.used
    bar("res", (dv >= 0 and "+" or "−") .. fmt_energy(math.abs(dv)), last.got / math.max(last.got, last.used, 1),
      dv >= 0 and GB.STATE.ok or GB.STATE.bad)
    b.res.value.style.font_color = dv >= 0 and GB.STATE.ok or GB.STATE.bad
  else
    bar("res", { "production-plus.pw-no-cycle" }, 0, CLR.LABEL)
    b.res.value.style.font_color = CLR.WHITE
  end
  if pv.gnote.a and pv.gnote.a.valid then pv.gnote.a.caption = { "production-plus.pw-g-a-storm-note" }; pv.gnote.a.style.font_color = CLR.LABEL end
  if pv.gnote.b and pv.gnote.b.valid then pv.gnote.b.caption = "" end
  if pv.gnote.d and pv.gnote.d.valid then pv.gnote.d.caption = { "production-plus.pw-g-d-storm-note" } end
  -- storm cycles, newest first
  if pv.cyc and pv.cyc.valid then
    GB.put(pv, "cyc", pv.cyc, function(r)
      local n = #sm.cycles
      if n == 0 then
        local l = r.add { type = "label", caption = { "production-plus.pw-no-cycle" } }
        l.style.font_color = CLR.LABEL
        return
      end
      local mx = 1
      for _, cy in ipairs(sm.cycles) do mx = math.max(mx, math.abs(cy.got - cy.used)) end
      local t = r.add { type = "table", column_count = 3 }
      t.style.horizontal_spacing = 6
      t.style.vertical_spacing = 3
      local fit = math.max(1, math.floor((GRAPH_H - 14) / 31))
      for k = n, math.max(1, n - fit + 1), -1 do
        local cy = sm.cycles[k]
        local dv = cy.got - cy.used
        local tip = { "production-plus.pw-cycle-tip", fmt_energy(cy.got), fmt_energy(cy.used), GB.fmt_dur(cy.len) }
        local l = t.add { type = "label", caption = k == n and { "production-plus.pw-cycle-last" } or { "production-plus.pw-cycle-n", n - k + 1 }, tooltip = tip }
        l.style.width = 56
        l.style.font_color = CLR.LABEL
        local pb = t.add { type = "progressbar", value = math.abs(dv) / mx, tooltip = tip }
        pb.style.width = 120
        pb.style.color = dv >= 0 and GB.STATE.ok or GB.STATE.bad
        local v = t.add { type = "label", caption = (dv >= 0 and "+" or "−") .. fmt_energy(math.abs(dv)), tooltip = tip }
        v.style.font_color = dv >= 0 and GB.STATE.ok or GB.STATE.bad
      end
    end)
  end
end

function PW.fill(player, st)
  local pv = st.power_view
  if not (pv and pv.head and pv.head.valid) then return end
  local ps = power_state(st)
  local rows = power_rows(st)
  local p, d, e, ecap, sat = 0, 0, 0, 0, nil
  for _, r in ipairs(rows) do
    if not ps.sel or r.n.key == ps.sel then
      p, d, e, ecap = p + r.p, d + r.d, e + r.e, ecap + r.cap
      if r.sat then sat = math.min(sat or 1, r.sat) end
    end
  end
  local cap = PW.capacity(player, st)
  local res = PW.reserve(player, st)
  local nets = 0
  for _, r in ipairs(rows) do if not r.idle then nets = nets + 1 end end
  -- banner
  local brown = sat and sat < 0.995
  local room = cap and (cap - d) / cap or nil
  local sev = brown and 2 or ((room and room < 0.1) and 1 or 0)
  local head
  if ps.scan and #rows == 0 then head = { "production-plus.power-scanning" }
  elseif brown then head = { "production-plus.pw-h-brown", string.format("%.1f", (sat or 1) * 100) }
  elseif cap then head = { "production-plus.pw-h-ok", fmt_power(d), fmt_power(cap) }
  else head = { "production-plus.pw-h-ok-nocap", fmt_power(d) } end
  local col = sev == 2 and GB.STATE.bad or (sev == 1 and GB.STATE.warn or GB.STATE.ok)
  pv.head.caption = head
  pv.head.style.font_color = col
  local sub = { "" }
  if room then sub[#sub + 1] = { "production-plus.pw-s-room", math.floor(room * 100 + 0.5) }; sub[#sub + 1] = "  ·  " end
  sub[#sub + 1] = { "production-plus.pw-s-nets", nets }
  sub[#sub + 1] = "  ·  "
  sub[#sub + 1] = ecap > 0 and { "production-plus.pw-s-acc", math.floor(e / ecap * 100 + 0.5) } or { "production-plus.pw-s-noacc" }
  pv.sub.caption = sub
  pv.icon.sprite = sev == 0 and pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark")
    or (sev == 1 and pick_sprite("utility/warning_icon", "utility/questionmark") or pick_sprite("utility/danger_icon", "utility/warning_icon"))
  -- headline bars
  local function bar(k, v, frac, color)
    local b = pv.bars[k]
    b.value.caption = v
    b.bar.value = math.max(0, math.min(1, frac or 0))
    b.bar.style.color = color
  end
  bar("sat", d > 0 and { "production-plus.pw-of", fmt_power(math.min(p, d)), fmt_power(d) } or "—", d > 0 and math.min(1, p / d) or 0,
    brown and GB.STATE.bad or GB.STATE.ok)
  bar("cap", cap and { "production-plus.pw-of", fmt_power(p), fmt_power(cap) } or { "production-plus.pg-scanning" }, cap and p / cap or 0,
    (room and room < 0.1) and GB.STATE.warn or { 0.35, 0.6, 1 })
  local rb = pv.bars.res
  if res.cap > 0 then
    rb.title.caption = { "production-plus.pw-bar-res-acc" }
    bar("res", { "production-plus.pw-of", fmt_energy(res.e), fmt_energy(res.cap) }, res.e / res.cap,
      res.e / res.cap < 0.2 and GB.STATE.bad or { 0.4, 0.85, 0.45 })
  elseif res.secs then
    rb.title.caption = { res.store > 0 and "production-plus.pw-bar-res-fuel-store" or "production-plus.pw-bar-res-fuel-belt" }
    bar("res", { "production-plus.pw-fuel-left", GB.fmt_dur(res.secs * 60) }, math.min(1, res.secs / 3600 / 4),
      res.secs < 600 and GB.STATE.bad or (res.secs < 3600 and GB.STATE.warn or { 0.95, 0.7, 0.25 }))
  else
    rb.title.caption = { "production-plus.pw-bar-res" }
    bar("res", { "production-plus.pw-res-none" }, 0, CLR.LABEL)
  end
  local sm = pv.storm and PW.storm(player, st)
  if sm and sm.on then PW.storm_fill(player, st, pv, sm, d, e, ecap, bar) end
  -- graph notes
  local ga = st.graphs[5]
  if sm then
    -- storm mode: notes say what the graphs are
  elseif pv.gnote.a and pv.gnote.a.valid then
    local minroom
    if cap and ga and ga.vals and ga.vals[3] then
      local q0 = ga.base or 0
      for q, v in pairs(ga.vals[3]) do if q >= q0 and v then minroom = math.min(minroom or 1e30, cap - v) end end
    end
    pv.gnote.a.caption = minroom and { "production-plus.pw-minroom", fmt_power(math.max(0, minroom)), math.floor(math.max(0, minroom) / cap * 100 + 0.5) } or ""
    pv.gnote.a.style.font_color = (minroom and minroom < cap * 0.1) and GB.STATE.warn or CLR.LABEL
  end
  if pv.gnote.d and pv.gnote.d.valid and not sm then
    pv.gnote.d.caption = res.cap > 0 and { "production-plus.pw-g-d-acc" } or (res.secs and { "production-plus.pw-g-d-fuel" } or { "production-plus.pw-res-none" })
  end
  -- lists
  local types = PW.types(player, st)
  local function row_list(r, what, list, total, show_all, changed)
    local n = show_all and #list or math.min(PW.TOP, #list)
    local W = (what == "producers" and pv.lw or (TG.TABLE_W - 16 - 8 - pv.lw)) - 16 - 16
    local nw = W - 24 - 80 - (changed and (130 + 70) or 90) - 24 - 5 * 8 - ((sm and not changed) and 120 or 0)
    local t = r.add { type = "table", column_count = changed and 6 or 5 }
    t.style.horizontal_spacing = 8
    t.style.vertical_spacing = 2
    t.style.top_margin = 4
    local maxd = 1
    if changed then for _, x in ipairs(list) do maxd = math.max(maxd, math.abs(x.delta)) end end
    for i = 1, n do
      local x = list[i]
      local groups = PW.type_groups(player, st, what, x.name)
      local tip = { "", { "production-plus.pw-type-tip", x.n, fmt_power(x.now), total > 0 and math.floor(x.now / total * 100 + 0.5) or 0 } }
      for k = 1, math.min(6, #groups) do
        local g = groups[k]
        tip[#tip + 1] = { "production-plus.pw-type-group", g.count or 0, g.label or "", fmt_power(GR.power_of(g)) }
      end
      if changed then tip[#tip + 1] = { "production-plus.pw-type-change", fmt_power(x.old), fmt_power(x.now) } end
      local on = changed and st.pw_line == x.name
      local tg = changed and { pp = "pw_line", name = x.name } or nil
      local proto = prototypes.entity[x.name]
      t.add { type = "sprite", sprite = pick_sprite("entity/" .. x.name, "item/" .. x.name, "utility/questionmark"), tooltip = tip, tags = tg }.style.size = 24
      local nm = t.add { type = "label", caption = { "production-plus.pw-type-name", proto and proto.localised_name or x.name, x.n }, tooltip = tip, tags = tg }
      nm.style.width = math.max(80, nw)
      if on then nm.style.font_color = CLR.SELECTED_TEXT end
      local lt = sm and sm.types and sm.types[x.name]
      local v = t.add { type = "label", tooltip = tip, tags = tg,
        caption = lt and { "production-plus.pw-light-val", fmt_power(lt.sum / SAMPLES), fmt_power(lt.peak) } or fmt_power(x.now) }
      v.style.width = lt and 200 or 80
      v.style.horizontal_align = "right"
      if changed then
        -- change since the start of the range: red to the right (up), green to the left (down)
        local fl = t.add { type = "flow", direction = "horizontal", tooltip = tip, tags = tg }
        fl.style.width = 130
        fl.style.horizontal_spacing = 0
        local half = 64
        local w = math.floor(math.min(1, math.abs(x.delta) / maxd) * half + 0.5)
        local up = x.delta > 0
        local left = fl.add { type = "progressbar", value = up and 0 or 1, tags = tg }
        left.style.width = half
        left.style.height = 8
        left.style.bar_width = 8
        left.style.color = GB.STATE.ok
        left.value = (not up) and (w / half) or 0
        local right = fl.add { type = "progressbar", value = up and (w / half) or 0, tags = tg }
        right.style.width = half
        right.style.height = 8
        right.style.bar_width = 8
        right.style.color = GB.STATE.bad
        local dl = t.add { type = "label", caption = (x.delta >= 0 and "+" or "−") .. fmt_power(math.abs(x.delta)), tooltip = tip, tags = tg }
        dl.style.width = 70
        dl.style.horizontal_align = "right"
        dl.style.font_color = math.abs(x.delta) < 1000 and CLR.LABEL or (up and GB.STATE.bad or GB.STATE.ok)
      else
        local b = t.add { type = "progressbar", value = total > 0 and x.now / total or 0, tooltip = tip }
        b.style.width = 90
        b.style.color = LINE_COLORS[KIND.color_slot(st, "pw|" .. x.name)]
      end
      t.add { type = "sprite-button", style = "mini_button", sprite = "utility/map",
        tags = { pp = "pw_tmap", what = what, name = x.name }, tooltip = { "production-plus.pg-map-tooltip" } }
    end
    if #list > PW.TOP then
      local more = r.add { type = "label", tags = { pp = "pw_all", what = what },
        caption = show_all and { "production-plus.pw-less" } or { "production-plus.pw-more", #list - PW.TOP } }
      more.style.font_color = { 0.55, 0.75, 1 }
      more.style.top_margin = 4
    end
    if #list == 0 then
      local l = r.add { type = "label", caption = ps.scan and { "production-plus.power-scanning" } or { "production-plus.pg-none" } }
      l.style.font_color = CLR.LABEL
    end
  end
  st.pw_all = st.pw_all or {}
  GB.put(pv, "prod", pv.prod, function(r)
    GB.caption(r, sm and { "production-plus.pw-generators" } or { "production-plus.pw-producers" }, { "production-plus.pw-producers-hint" })
    row_list(r, "producers", types.producers, types.ptot, st.pw_all.producers, false)
    if #types.acc > 0 then
      -- accumulators: storage, not a producer
      local h = GB.caption(r, { "production-plus.pw-storage" }, { "production-plus.pw-storage-hint" })
      h.style.top_margin = 8
      local t = r.add { type = "table", column_count = 3 }
      t.style.horizontal_spacing = 8
      for _, x in ipairs(types.acc) do
        local proto = prototypes.entity[x.name]
        local net = x.inw - x.outw
        local tip = { "production-plus.pw-acc-tip", fmt_power(x.inw), fmt_power(x.outw) }
        t.add { type = "sprite", sprite = pick_sprite("entity/" .. x.name, "item/" .. x.name, "utility/questionmark"), tooltip = tip }.style.size = 24
        local nm = t.add { type = "label", caption = { "production-plus.pw-type-name", proto and proto.localised_name or x.name, x.n }, tooltip = tip }
        nm.style.width = pv.lw - 16 - 16 - 24 - 16 - 260
        local v = t.add { type = "label", tooltip = tip,
          caption = { "", ecap > 0 and { "production-plus.pw-acc-charge", fmt_energy(e), fmt_energy(ecap), math.floor(e / ecap * 100 + 0.5) } or "",
            math.abs(net) > 1000 and { net > 0 and "production-plus.pw-acc-in" or "production-plus.pw-acc-out", fmt_power(math.abs(net)) } or "" } }
        v.style.width = 260
        v.style.horizontal_align = "right"
      end
    end
  end)
  GB.put(pv, "cons", pv.cons, function(r)
    GB.caption(r, { "production-plus.pw-changed" }, { "production-plus.pw-changed-hint" })
    row_list(r, "consumers", types.consumers, types.ctot, st.pw_all.consumers, true)
  end)
end

-- Map button on a type row: show that type's groups on the map, the overlay stepping through them.
function PW.type_map(player, st, what, name)
  local groups = PW.type_groups(player, st, what, name)
  local g = groups[1]
  local surface = g and game.surfaces[g.surface or ""]
  if not surface then
    player.print { "production-plus.net-none-found", { "production-plus.net-" .. what } }
    return
  end
  pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { (g.x1 + g.x2) / 2, (g.y1 + g.y2) / 2 }, surface = surface }
  end)
  if st.gr_map then GR.finish(player, st) end
  GR.ov_show(player, st, what, surface, groups)
  if st.gr_map then GR.pick(player, st, 1, "fit") end
end

local function build_power(parent, player, st)
  return PW.build(parent, player, st)
end

---------------------------------------------------------------------------
-- Electric network window (0.4.0): opened from a pole instead of the game's own window.
-- One network, right now: a verdict, three bars, one graph (where the power comes from
-- against what's asked), problems (cause, effect, fix), generators, consumers, the pole.
---------------------------------------------------------------------------

PW.NW = { W = 1120, GRAPH_H = 170, SLOT = 0, SCAN_EVERY = 600, BUDGET = 1500, POINTS = 75,
  SCALES = { "one_minute", "ten_minutes", "one_hour" }, RING = 3600 }
PW.NW_COLORS = {
  { r = 0.35, g = 0.51, b = 0.78 }, { r = 0.78, g = 0.63, b = 0.29 }, { r = 0.62, g = 0.4, b = 0.8 },
  { r = 0.3, g = 0.7, b = 0.7 }, { r = 0.8, g = 0.45, b = 0.35 }, { r = 0.55, g = 0.55, b = 0.55 },
}
PW.NW_ACC = { r = 0.36, g = 0.78, b = 0.38 }

-- The network a pole belongs to: the whole network, its sub-network ids, its key (smallest id,
-- the same key the Power tab uses for names).
function PW.nw_net(pole)
  local sub = pole.valid and pole.electric_network
  local net = sub and sub.valid and sub.parent_network
  if not (net and net.valid) then return nil end
  local subs, key = {}, nil
  for _, s in ipairs(net.sub_networks) do
    subs[s.id] = true
    if not key or s.id < key then key = s.id end
  end
  subs[pole.electric_network_id] = true
  key = key or pole.electric_network_id
  return net, subs, tostring(key)
end

-- Names on the network from its statistics: generators, consumers, accumulators.
function PW.nw_names(net)
  local p, c, a = flow_names(net)
  return p or {}, c or {}, a or {}
end
-- Supply: what the generators give plus what the accumulators give back.
function PW.nw_supply_names(nw)
  local out = {}
  for _, n in ipairs(nw.prod or {}) do out[#out + 1] = n end
  for _, n in ipairs(nw.acc or {}) do out[#out + 1] = n end
  return out
end
-- The window's graph lines (again when the capacity moves by more than 5%).
function PW.nw_series(nw)
  local ns = nw and nw.ns
  local g = ns and ns.graphs[PW.NW.SLOT]
  if not g then return end
  local cap = PW.nw_capacity(nw)
  g.unit, g.signed, g.brownout = "W", false, true
  if (g.ceil or 0) ~= (cap or 0) and math.abs((g.ceil or 0) - (cap or 0)) > (cap or 0) * 0.05 then g.dirty = true end
  g.ceil = cap
  g.stages = cap and { { v = cap, label = { "production-plus.pw-capacity-line", fmt_power(cap) } } } or nil
  local bk = "nw|" .. tostring(nw.key)
  if g.sig ~= bk then
    g.descs = {
      { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|p", net_key = nw.key, field = 1,
        color = PW.PD_COLORS.production, sprite = pick_sprite("item/steam-engine", "item/small-electric-pole") },
      { custom = true, pwhist = true, pl = true, bkey = bk, key = bk .. "|d", net_key = nw.key, field = 2,
        color = PW.PD_COLORS.demand, sprite = pick_sprite("item/assembling-machine-1", "item/small-lamp", "item/small-electric-pole") },
    }
    g.sig, g.dirty, g.panel = bk, true, "power"
  end
end

function PW.nw_open(player, st, pole)
  local net, subs, key = PW.nw_net(pole)
  if not net then return false end
  local old = player.gui.screen.pp_netwin
  if old and old.valid then old.destroy() end
  PW.nw_clear(st)
  local nw = { pole = pole, surface = pole.surface, net = net, subs = subs, key = key,
    scale = (st.nw_scale or "ten_minutes"), objs = {} }
  nw.prod, nw.cons, nw.acc = PW.nw_names(net)
  st.nw = nw
  storage.nw_open = storage.nw_open or {}
  storage.nw_open[player.index] = true
  PW.nw_build(player, st)
  PW.nw_scan_start(player, st)
  PW.nw_pole_info(player, st)
  PW.nw_fill(player, st)
  PW.nw_series(st.nw)
  return true
end

function PW.nw_clear(st)
  local nw = st.nw
  if nw then
    for _, o in ipairs(nw.objs or {}) do if o.valid then o.destroy() end end
    for _, g in pairs(nw.ns and nw.ns.graphs or {}) do destroy_graph_objects(g) end
  end
  st.nw = nil
end

function PW.nw_close(player)
  local st = get_state(player.index)
  local f = player.gui.screen.pp_netwin
  if f and f.valid then f.destroy() end
  PW.nw_clear(st)
  if storage.nw_open then storage.nw_open[player.index] = nil end
end

function PW.nw_build(player, st)
  local nw = st.nw
  local W = PW.NW.W
  local f = player.gui.screen.add { type = "frame", name = "pp_netwin", direction = "vertical" }
  f.auto_center = true
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.drag_target = f
  bar.add { type = "label", style = "frame_title", caption = { "production-plus.nw-title" }, ignored_by_interaction = true }
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "nw_close" } }
  local body = f.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  body.style.width = W
  body.style.padding = 8
  local el = {}
  nw.el = el
  -- header: name, place, size; buttons
  local h = body.add { type = "frame", style = "pp_cell", direction = "horizontal" }
  h.style.horizontally_stretchable = true
  h.style.padding = { 4, 10 }
  h.style.vertical_align = "center"
  el.name = h.add { type = "label", caption = "" }
  el.name.style.font = "heading-2"
  el.name.style.font_color = { 1, 0.9, 0.75 }
  el.name.style.right_margin = 6
  el.ren = h.add { type = "sprite-button", style = "mini_button", tags = { pp = "nw_ren" }, tooltip = { "production-plus.net-rename-tooltip" },
    sprite = pick_sprite("utility/rename_icon", "utility/rename_icon_small_white", "utility/edit") }
  el.size = h.add { type = "label", caption = "" }
  el.size.style.font_color = CLR.LABEL
  local push = h.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  h.add { type = "button", caption = { "production-plus.nw-map" }, tags = { pp = "nw_map" }, tooltip = { "production-plus.nw-map-tooltip" } }
  h.add { type = "button", caption = { "production-plus.nw-tab" }, tags = { pp = "nw_tab" }, tooltip = { "production-plus.nw-tab-tooltip" } }
  h.add { type = "button", caption = { "production-plus.vanilla-view" }, tags = { pp = "nw_vanilla" }, tooltip = { "production-plus.nw-vanilla-tooltip" } }
  -- verdict
  local v = body.add { type = "frame", style = "pp_cell", direction = "vertical" }
  v.style.horizontally_stretchable = true
  v.style.top_margin = 6
  v.style.padding = { 4, 10 }
  el.head = v.add { type = "label", caption = { "production-plus.power-scanning" } }
  el.head.style.font = "heading-2"
  el.detail = v.add { type = "label", caption = "" }
  el.detail.style.single_line = false
  el.detail.style.maximal_width = W - 40
  -- bars
  local hb = body.add { type = "flow", direction = "horizontal" }
  hb.style.horizontal_spacing = 8
  hb.style.top_margin = 6
  local bw = math.floor((W - 16 - 16) / 3)
  el.bars = {}
  for _, k in ipairs({ "met", "gen", "acc" }) do
    local fr = hb.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = { "production-plus.nw-bar-" .. k .. "-tooltip" } }
    fr.style.width = bw
    fr.style.padding = { 4, 10 }
    local top = fr.add { type = "flow", direction = "horizontal" }
    local l = top.add { type = "label", caption = { "production-plus.nw-bar-" .. k } }
    l.style.font_color = CLR.LABEL
    local p2 = top.add { type = "empty-widget" }
    p2.style.horizontally_stretchable = true
    local val = top.add { type = "label", caption = "…" }
    val.style.font = "default-bold"
    local b = fr.add { type = "progressbar", value = 0 }
    b.style.width = bw - 20
    b.style.height = 10
    b.style.bar_width = 10
    local note = fr.add { type = "label", caption = "" }
    note.style.font_color = { 0.82, 0.82, 0.82 }
    el.bars[k] = { value = val, bar = b, note = note }
  end
  -- graph
  local gf = body.add { type = "frame", style = "pp_cell", direction = "vertical" }
  gf.style.horizontally_stretchable = true
  gf.style.top_margin = 6
  gf.style.padding = { 4, 8 }
  local gh_ = gf.add { type = "flow", direction = "horizontal" }
  gh_.style.vertical_align = "center"
  local gt = gh_.add { type = "label", caption = { "production-plus.nw-graph" } }
  gt.style.font_color = { 1, 0.9, 0.75 }
  -- (i): what the graph shows
  local ic = KIND.info_img()
  if ic then
    local info = gh_.add { type = "sprite", sprite = ic, tooltip = { "production-plus.nw-graph-tooltip" } }
    info.style.size = 16
    info.style.stretch_image_to_widget_size = true
    info.style.left_margin = 4
  end
  local p3 = gh_.add { type = "empty-widget" }
  p3.style.horizontally_stretchable = true
  el.scales = {}
  for _, sk in ipairs(PW.NW.SCALES) do
    local b = gh_.add { type = "button", caption = { "production-plus.nw-scale-" .. sk }, tags = { pp = "nw_scale", scale = sk } }
    b.style.minimal_width = 48
    b.style.height = 24
    b.style.padding = 0
    if nw.scale == sk then b.enabled = false end
    el.scales[sk] = b
  end
  -- the graph: the Power tab's engine (supply and demand lines, red where demand is above
  -- supply, capacity dashed), on its own small state so it never touches the main window's
  local gw = W - 16 - 16
  local ns = setmetatable({}, { __index = st })
  for k, v in pairs({ kind = "power", view = "nw", scale = nw.scale, graphs = {}, buf_sig = "", graph_n = false, hover = false,
    power = { nets = { { net = nw.net, key = nw.key, prod_names = PW.nw_supply_names(nw), cons_names = nw.cons } } } }) do
    rawset(ns, k, v)
  end
  nw.ns = ns
  add_camera(gf, player, ns, PW.NW.SLOT, "power", gw, PW.NW.GRAPH_H)
  el.legend = gf.add { type = "label", caption = { "production-plus.nw-legend" } }
  el.legend.style.font_color = { 0.75, 0.75, 0.75 }
  -- problems | generators and consumers
  local row = body.add { type = "flow", direction = "horizontal" }
  row.style.horizontal_spacing = 8
  row.style.top_margin = 6
  local lw = math.floor((W - 16 - 8) / 2)
  nw.lw = lw
  el.prob = GB.region(row, "nw_prob", lw, 230, true)
  el.lists = GB.region(row, "nw_lists", W - 16 - 8 - lw, 230, true)
  -- this pole
  local pf = body.add { type = "frame", style = "pp_cell", direction = "horizontal" }
  pf.style.horizontally_stretchable = true
  pf.style.top_margin = 6
  pf.style.padding = { 4, 10 }
  local pt = pf.add { type = "label", caption = { "production-plus.nw-pole" } }
  pt.style.font = "default-bold"
  pt.style.font_color = { 1, 0.9, 0.75 }
  el.pole = pf.add { type = "label", caption = "" }
  el.pole.style.left_margin = 8
  nw.view = { sigs = {}, el = {} }
  player.opened = f
end

---------------------------------------------------------------------------
-- The scan: the network's buildings, spread over ticks (every PW.NW.SCAN_EVERY ticks)
---------------------------------------------------------------------------

function PW.nw_scan_start(player, st)
  local nw = st.nw
  if not (nw and nw.surface.valid) then return end
  local s = { phase = "poles", i = 0, t0 = game.tick, gens = {}, cons = {}, poles = 0, own = {}, other = {},
    fuel = { n = 0, w = 0, pos = {} }, sw = { n = 0, pos = {} }, accn = 0, steam_sup = 0 }
  s.list = nw.surface.find_entities_filtered { type = "electric-pole", force = player.force }
  nw.scan = s
end

function PW.nw_bbox(s, p)
  if not s.x1 then s.x1, s.y1, s.x2, s.y2 = p.x, p.y, p.x, p.y return end
  if p.x < s.x1 then s.x1 = p.x end
  if p.y < s.y1 then s.y1 = p.y end
  if p.x > s.x2 then s.x2 = p.x end
  if p.y > s.y2 then s.y2 = p.y end
end

PW.NW_MAXW = {}
function PW.nw_maxw(e, prod)
  local q = e.quality and e.quality.name or "normal"
  local k = e.name .. "/" .. q .. (prod and "/p" or "/c")
  local w = PW.NW_MAXW[k]
  if w == nil then
    w = 0
    pcall(function()
      if prod then w = (e.prototype.get_max_energy_production(q) or 0) * 60
      else w = (e.prototype.get_max_energy_usage(q) or 0) * 60 end
    end)
    PW.NW_MAXW[k] = w
  end
  return w
end

PW.NW_STATUS = nil
function PW.nw_status_name(s)
  if not PW.NW_STATUS then
    PW.NW_STATUS = {}
    for k, v in pairs(defines.entity_status) do PW.NW_STATUS[v] = k end
  end
  return PW.NW_STATUS[s] or "other"
end

function PW.nw_scan_step(player, st)
  local nw = st.nw
  local s = nw and nw.scan
  if not s then
    if nw and game.tick - (nw.scanned or 0) >= PW.NW.SCAN_EVERY then PW.nw_scan_start(player, st) end
    return
  end
  if not nw.surface.valid then return end
  local budget = PW.NW.BUDGET
  local subs = nw.subs
  if s.phase == "poles" then
    local last = math.min(#s.list, s.i + budget)
    for k = s.i + 1, last do
      local p = s.list[k]
      if p.valid then
        local id = p.electric_network_id
        local pos = p.position
        local reach = 0
        pcall(function() reach = p.prototype.get_max_wire_distance(p.quality) end)
        if id and subs[id] then
          s.poles = s.poles + 1
          PW.nw_bbox(s, pos)
          s.own[#s.own + 1] = { x = pos.x, y = pos.y, r = reach }
        elseif id then
          s.other[#s.other + 1] = { x = pos.x, y = pos.y, r = reach, e = p }
        end
      end
    end
    s.i = last
    if s.i >= #s.list then
      s.phase, s.i = "ents", 0
      s.list = {}
      if s.x1 then
        local area = { { s.x1 - 16, s.y1 - 16 }, { s.x2 + 16, s.y2 + 16 } }
        local names = {}
        for _, nm in ipairs(nw.prod) do if prototypes.entity[nm] then names[#names + 1] = nm end end
        for _, nm in ipairs(nw.cons) do if prototypes.entity[nm] then names[#names + 1] = nm end end
        for _, nm in ipairs(nw.acc) do if prototypes.entity[nm] then names[#names + 1] = nm end end
        if #names > 0 then s.list = nw.surface.find_entities_filtered { area = area, name = names, force = player.force } end
        s.extra = nw.surface.find_entities_filtered { area = area, type = { "boiler", "power-switch" }, force = player.force }
      end
      s.isprod, s.isacc = {}, {}
      for _, nm in ipairs(nw.prod) do s.isprod[nm] = true end
      for _, nm in ipairs(nw.acc) do s.isacc[nm] = true end
    end
    return
  end
  if s.phase == "ents" then
    local last = math.min(#s.list, s.i + budget)
    local S = defines.entity_status
    for k = s.i + 1, last do
      local e = s.list[k]
      if e.valid and e.electric_network_id and subs[e.electric_network_id] then
        local nm = e.name
        if s.isacc[nm] then
          s.accn = s.accn + 1
        elseif s.isprod[nm] then
          local x = s.gens[nm]
          if not x then x = { name = nm, n = 0, run = 0, max = 0, idle = {} }; s.gens[nm] = x end
          x.n = x.n + 1
          x.max = x.max + PW.nw_maxw(e, true)
          local working = e.status == S.working
          if not working then
            local ok, g = pcall(function() return e.energy_generated_last_tick end)
            working = ok and g and g > 0
          end
          if working then x.run = x.run + 1
          else
            local why = PW.nw_status_name(e.status)
            local b = x.idle[why]
            if not b then b = { n = 0, pos = {} }; x.idle[why] = b end
            b.n = b.n + 1
            if #b.pos < 400 then b.pos[#b.pos + 1] = e.position end
          end
        else
          local x = s.cons[nm]
          if not x then x = { name = nm, n = 0, pos = {} }; s.cons[nm] = x end
          x.n = x.n + 1
          if #x.pos < 400 then x.pos[#x.pos + 1] = e.position end
        end
      end
    end
    s.i = last
    if s.i >= #s.list then s.phase, s.i, s.list = "extra", 0, s.extra or {} end
    return
  end
  if s.phase == "extra" then
    local last = math.min(#s.list, s.i + budget)
    local S = defines.entity_status
    for k = s.i + 1, last do
      local e = s.list[k]
      if e.valid then
        if e.type == "boiler" then
          local w = PW.nw_maxw(e, false)
          s.steam_sup = s.steam_sup + w
          if e.status == S.no_fuel then
            s.fuel.n = s.fuel.n + 1
            s.fuel.w = s.fuel.w + w
            if #s.fuel.pos < 400 then s.fuel.pos[#s.fuel.pos + 1] = e.position end
          end
        elseif e.type == "power-switch" then
          local ok, on = pcall(function() return e.power_switch_state end)
          if ok and on == false then
            s.sw.n = s.sw.n + 1
            s.sw.pos[#s.sw.pos + 1] = e.position
          end
        end
      end
    end
    s.i = last
    if s.i >= #s.list then s.phase = "near" end
    return
  end
  if s.phase == "near" then
    -- poles of another network within wire reach of one of ours (not wired together)
    local CELL = 32
    local grid = {}
    for _, p in ipairs(s.other) do
      local k = math.floor(p.x / CELL) .. "," .. math.floor(p.y / CELL)
      local c = grid[k]
      if not c then c = {}; grid[k] = c end
      c[#c + 1] = p
    end
    local near, n, pos = {}, 0, {}
    local checked = 0
    for _, p in ipairs(s.own) do
      checked = checked + 1
      if checked > 20000 then break end
      local cx, cy = math.floor(p.x / CELL), math.floor(p.y / CELL)
      local hit
      for dx = -1, 1 do
        for dy = -1, 1 do
          for _, q in ipairs(grid[(cx + dx) .. "," .. (cy + dy)] or {}) do
            local d = math.sqrt((p.x - q.x) ^ 2 + (p.y - q.y) ^ 2)
            if d <= math.min(p.r, q.r) and (not hit or d < hit.d) then hit = { d = d, q = q } end
          end
        end
      end
      if hit then
        n = n + 1
        if #pos < 200 then pos[#pos + 1] = { x = p.x, y = p.y } end
        if not near.d or hit.d < near.d then near = { d = hit.d, q = hit.q } end
      end
    end
    s.near = { n = n, pos = pos, d = near.d, other = near.q and near.q.e }
    -- done: keep the result, note new problems as events on the graph
    local old = nw.res
    nw.res = s
    nw.scan = nil
    nw.scanned = game.tick
    if s.fuel.n > 0 and not (old and old.fuel.n > 0) and old then
      PW.nw_event(nw, "fuel", s.fuel.w)
    end
  end
end

-- Events (shown on the graph): kept per network for a while.
function PW.nw_event(nw, kind, v)
  storage.nw_events = storage.nw_events or {}
  local list = storage.nw_events[nw.key]
  if not list then list = {}; storage.nw_events[nw.key] = list end
  list[#list + 1] = { t = game.tick, kind = kind, v = v }
  while #list > 50 do table.remove(list, 1) end
end

-- Name of the network another pole belongs to (named in the Power tab or by place).
function PW.nw_other_name(player, st, pole)
  if not (pole and pole.valid) then return nil end
  local _, _, key = PW.nw_net(pole)
  local ps = power_state(st)
  return key and ps.names[key] or nil
end

---------------------------------------------------------------------------
-- Live values (every half second) and the panel
---------------------------------------------------------------------------

function PW.nw_live(nw)
  local net = nw.net
  local L = { gens = {}, cons = {}, p = 0, d = 0, ain = 0, aout = 0 }
  pcall(function()
    local stats = net.statistics
    for _, nm in ipairs(nw.prod) do
      local w = PW.flow_w(stats, nm, "output")
      L.gens[nm] = w
      L.p = L.p + w
    end
    for _, nm in ipairs(nw.cons) do
      local w = PW.flow_w(stats, nm, "input")
      L.cons[nm] = w
      L.d = L.d + w
    end
    for _, nm in ipairs(nw.acc) do
      L.ain = L.ain + PW.flow_w(stats, nm, "input")
      L.aout = L.aout + PW.flow_w(stats, nm, "output")
    end
    local f = net.flow_last_tick
    local sat = f.consumption_satisfaction or 1
    if sat > 1.0001 then sat = sat / 100 end
    L.sat = (L.d > 0) and sat or nil
    L.e, L.cap = f.accumulator_energy or 0, f.accumulator_capacity or 0
  end)
  L.asked = (L.sat and L.sat > 0.01) and L.d / L.sat or L.d
  return L
end

-- Generating capacity from the scan: steam generators capped by the boilers near the network.
function PW.nw_capacity(nw)
  local r = nw.res
  if not r then return nil end
  local other, steam = 0, 0
  for nm, x in pairs(r.gens) do
    if PW.steam_gen(nm) then steam = steam + x.max else other = other + x.max end
  end
  local now = 0
  if nw.L then for nm, w in pairs(nw.L.gens) do if PW.steam_gen(nm) then now = now + w end end end
  local capped = r.steam_sup > 0 and r.steam_sup >= now * 0.98
  local c = other + (capped and math.min(steam, r.steam_sup) or steam)
  return c > 0 and c or nil
end

function PW.nw_record(nw, L)
  storage.nw_ring = storage.nw_ring or {}
  local ring = storage.nw_ring[nw.key]
  if not ring then ring = { t = {}, a = {}, s = {} }; storage.nw_ring[nw.key] = ring end
  local n = #ring.t
  if n > 0 and game.tick - ring.t[n] < 60 then return end
  ring.t[n + 1], ring.a[n + 1], ring.s[n + 1] = game.tick, L.asked, L.sat or 1
  if n + 1 > PW.NW.RING then
    table.remove(ring.t, 1); table.remove(ring.a, 1); table.remove(ring.s, 1)
  end
end

function PW.nw_problems(player, st, L, cap)
  local nw, r = st.nw, st.nw.res
  local out = {}
  local function add(sev, cap_, pos, cost)
    out[#out + 1] = { sev = sev, cap = cap_, pos = pos, cost = cost or 0 }
  end
  if L.sat and L.sat < 0.995 then
    add(3, { "production-plus.nw-p-brown", math.floor(L.sat * 100 + 0.5), GB.fmt_dur(game.tick - (nw.brown_t or game.tick)),
      fmt_power(L.asked - L.d) }, nil, L.asked - L.d)
  end
  if r then
    if r.fuel.n > 0 then
      add(3, { "production-plus.nw-p-fuel", r.fuel.n, fmt_power(r.fuel.w) }, r.fuel.pos, r.fuel.w)
    end
    for nm, x in pairs(r.gens) do
      for why, b in pairs(x.idle) do
        -- idle because nothing needs them isn't a problem
        if why == "normal" or why == "working" then goto skip end
        local proto = prototypes.entity[nm]
        add(2, { "production-plus.nw-p-idle", b.n, proto and proto.localised_name or nm, { "?", { "production-plus.nw-st-" .. why }, why } }, b.pos)
        ::skip::
      end
    end
    if r.sw.n > 0 then add(1, { "production-plus.nw-p-switch", r.sw.n }, r.sw.pos) end
    if r.near and r.near.n > 0 then
      local other = PW.nw_other_name(player, st, r.near.other)
      add(1, { "production-plus.nw-p-near", r.near.n, math.floor(r.near.d + 0.5), other or { "production-plus.nw-another" } }, r.near.pos)
    end
  end
  if L.cap > 0 and L.e < L.cap * 0.01 then
    add(2, { "production-plus.nw-p-acc-empty", nw.empty_t and GB.fmt_dur(game.tick - nw.empty_t) or "—" }, nil)
  elseif L.cap > 0 and L.aout > L.ain + 1000 and not (L.sat and L.sat < 0.995) then
    local secs = L.e / math.max(1, L.aout - L.ain)
    add(1, { "production-plus.nw-p-acc-drain", GB.fmt_dur(secs * 60) }, nil)
  end
  table.sort(out, function(a, b)
    if a.sev ~= b.sev then return a.sev > b.sev end
    return a.cost > b.cost
  end)
  return out
end

function PW.nw_fill(player, st)
  local nw = st.nw
  if not (nw and nw.el and nw.el.head.valid) then return end
  if not nw.net.valid then
    -- the network changed (split or merged): follow the pole
    if nw.pole.valid then PW.nw_open(player, st, nw.pole) else PW.nw_close(player) end
    return
  end
  local el = nw.el
  local L = PW.nw_live(nw)
  nw.L = L
  PW.nw_record(nw, L)
  local brown = L.sat and L.sat < 0.995
  if brown then nw.brown_t = nw.brown_t or game.tick else nw.brown_t = nil end
  local empty = L.cap > 0 and L.e < L.cap * 0.01
  if empty then
    if not nw.empty_t then nw.empty_t = game.tick; PW.nw_event(nw, "empty") end
  else nw.empty_t = nil end
  local cap = PW.nw_capacity(nw)
  local probs = PW.nw_problems(player, st, L, cap)
  nw.probs = probs
  local r = nw.res
  -- header
  local ps = power_state(st)
  local name = ps.names[nw.key]
  el.name.caption = name or { "production-plus.nw-unnamed" }
  local pos = nw.pole.valid and nw.pole.position
  el.size.caption = { "production-plus.nw-size", nw.surface.valid and (nw.surface.planet and nw.surface.planet.prototype.localised_name or nw.surface.name) or "",
    r and r.poles or "…", r and (function() local n = 0 for _, x in pairs(r.cons) do n = n + x.n end return n end)() or "…" }
  -- verdict
  local head, detail, col
  if brown then
    col = GB.STATE.bad
    head = { "production-plus.nw-v-brown", math.floor(L.sat * 100 + 0.5) }
    detail = { "", { "production-plus.nw-v-brown-d", fmt_power(L.asked - L.d) } }
    if empty and nw.empty_t then detail[#detail + 1] = { "production-plus.nw-v-dry", GB.fmt_dur(game.tick - nw.empty_t) } end
    local top
    for _, p in ipairs(probs) do if p.cap[1] ~= "production-plus.nw-p-brown" then top = p break end end
    if top then detail[#detail + 1] = { "production-plus.nw-v-cause", top.cap } end
  elseif L.cap > 0 and L.aout > L.ain + 1000 then
    col = GB.STATE.warn
    local secs = L.e / math.max(1, L.aout - L.ain)
    head = { "production-plus.nw-v-acc", GB.fmt_dur(secs * 60) }
    detail = { "production-plus.nw-v-acc-d", fmt_power(L.aout - L.ain), fmt_energy(L.e) }
  elseif cap and L.p > cap * 0.9 then
    col = GB.STATE.warn
    head = { "production-plus.nw-v-tight", fmt_power(math.max(0, cap - L.p)) }
    detail = { "production-plus.nw-v-tight-d", math.floor(L.p / cap * 100 + 0.5) }
  else
    col = GB.STATE.ok
    head = cap and { "production-plus.nw-v-ok", fmt_power(math.max(0, cap - L.p)) } or { "production-plus.nw-v-ok-nocap" }
    detail = L.cap > 0 and { "production-plus.nw-v-ok-acc", math.floor(L.e / L.cap * 100 + 0.5) } or ""
  end
  el.head.caption = head
  el.head.style.font_color = col
  el.detail.caption = detail
  -- bars
  local function bar(k, val, frac, color, note)
    local b = el.bars[k]
    b.value.caption = val
    b.bar.value = math.max(0, math.min(1, frac or 0))
    b.bar.style.color = color
    b.note.caption = note or ""
  end
  bar("met", L.d > 0 and { "production-plus.pw-of", fmt_power(L.d), fmt_power(L.asked) } or "—",
    L.d > 0 and (L.sat or 1) or 0, brown and GB.STATE.bad or GB.STATE.ok,
    brown and { "production-plus.nw-n-slow", math.floor(L.sat * 100 + 0.5) } or { "production-plus.nw-n-full" })
  local lost = r and r.fuel.w or 0
  bar("gen", cap and { "production-plus.pw-of", fmt_power(L.p), fmt_power(cap) } or fmt_power(L.p), cap and L.p / cap or 0,
    (cap and L.p > cap * 0.97) and GB.STATE.bad or ((cap and L.p > cap * 0.9) and GB.STATE.warn or { 0.35, 0.6, 1 }),
    not cap and { "production-plus.pg-scanning" }
      or (L.p > cap * 0.97 and (lost > 0 and { "production-plus.nw-n-max-fuel", fmt_power(lost) } or { "production-plus.nw-n-max" })
      or { "production-plus.nw-n-room", fmt_power(cap - L.p) }))
  if L.cap > 0 then
    local note
    if empty then note = { "production-plus.nw-n-empty" }
    elseif L.aout > L.ain + 1000 then note = { "production-plus.nw-n-drain", GB.fmt_dur(L.e / (L.aout - L.ain) * 60) }
    elseif L.ain > L.aout + 1000 then note = { "production-plus.nw-n-charge", fmt_power(L.ain - L.aout) }
    else note = { "production-plus.nw-n-idle" } end
    bar("acc", { "production-plus.pw-of", fmt_energy(L.e), fmt_energy(L.cap) }, L.e / L.cap,
      L.e < L.cap * 0.2 and GB.STATE.bad or PW.NW_ACC, note)
  else
    bar("acc", { "production-plus.pw-res-none" }, 0, CLR.LABEL, { "production-plus.nw-n-noacc" })
  end
  -- problems
  GB.put(nw.view, "prob", el.prob, function(rr)
    GB.caption(rr, { "production-plus.nw-problems" }, { "production-plus.nw-problems-hint" })
    if #probs == 0 then
      local l = rr.add { type = "label", caption = r and { "production-plus.nw-p-none" } or { "production-plus.pg-scanning" } }
      l.style.font_color = GB.STATE.ok
      return
    end
    for i, p in ipairs(probs) do
      local c = p.sev >= 3 and GB.STATE.bad or (p.sev == 2 and GB.STATE.warn or CLR.LABEL)
      local l = rr.add { type = "label", caption = { "", "● ", p.cap }, tags = p.pos and { pp = "nw_prob", i = i } or nil,
        tooltip = p.pos and { "production-plus.nw-prob-tooltip" } or nil }
      l.style.font_color = c
      l.style.single_line = false
      l.style.maximal_width = nw.lw - 40
    end
  end)
  -- generators and consumers
  GB.put(nw.view, "lists", el.lists, function(rr)
    GB.caption(rr, { "production-plus.nw-gens" }, { "production-plus.nw-gens-hint" })
    local t = rr.add { type = "table", column_count = 4 }
    t.style.horizontal_spacing = 10
    local gl = {}
    for _, nm in ipairs(nw.prod) do gl[#gl + 1] = nm end
    table.sort(gl, function(a, b) return (L.gens[a] or 0) > (L.gens[b] or 0) end)
    for _, nm in ipairs(gl) do
      local x = r and r.gens[nm]
      if r and not x and (L.gens[nm] or 0) < 1 then goto next_gen end
      local proto = prototypes.entity[nm]
      t.add { type = "sprite", sprite = pick_sprite("entity/" .. nm, "item/" .. nm, "utility/questionmark") }.style.size = 20
      local nl = t.add { type = "label", caption = { "production-plus.pw-type-name", proto and proto.localised_name or nm, x and x.n or "…" } }
      nl.style.width = 210
      local v = t.add { type = "label", caption = (x and x.max > 0) and { "production-plus.pw-of", fmt_power(L.gens[nm] or 0), fmt_power(x.max) } or fmt_power(L.gens[nm] or 0) }
      v.style.width = 150
      v.style.horizontal_align = "right"
      local run = t.add { type = "label", caption = x and { "production-plus.nw-running", x.run, x.n } or "" }
      if x and x.run < x.n then run.style.font_color = GB.STATE.warn end
      ::next_gen::
    end
    for _, nm in ipairs(nw.acc) do
      local proto = prototypes.entity[nm]
      t.add { type = "sprite", sprite = pick_sprite("entity/" .. nm, "item/" .. nm, "utility/questionmark") }.style.size = 20
      local nl = t.add { type = "label", caption = { "production-plus.pw-type-name", proto and proto.localised_name or nm, r and r.accn or "…" } }
      nl.style.width = 210
      local v = t.add { type = "label", caption = L.aout > 1000 and { "production-plus.nw-acc-giving", fmt_power(L.aout) }
        or (L.ain > 1000 and { "production-plus.nw-acc-taking", fmt_power(L.ain) } or { "production-plus.nw-n-idle" }) }
      v.style.width = 150
      v.style.horizontal_align = "right"
      local s = t.add { type = "label", caption = L.cap > 0 and string.format("%d%%", math.floor(L.e / L.cap * 100 + 0.5)) or "" }
      if empty then s.style.font_color = GB.STATE.bad end
    end
    local h = GB.caption(rr, { "production-plus.nw-cons" }, { "production-plus.nw-cons-hint" })
    h.style.top_margin = 8
    local ct = rr.add { type = "table", column_count = 4 }
    ct.style.horizontal_spacing = 10
    local cl = {}
    for nm, w in pairs(L.cons) do if w > 0 then cl[#cl + 1] = nm end end
    table.sort(cl, function(a, b) return L.cons[a] > L.cons[b] end)
    for i = 1, math.min(12, #cl) do
      local nm = cl[i]
      local x = r and r.cons[nm]
      local proto = prototypes.entity[nm]
      local tg = { pp = "nw_cons", name = nm }
      ct.add { type = "sprite", sprite = pick_sprite("entity/" .. nm, "item/" .. nm, "utility/questionmark"), tags = tg,
        tooltip = { "production-plus.nw-cons-tooltip" } }.style.size = 20
      local nl = ct.add { type = "label", caption = { "production-plus.pw-type-name", proto and proto.localised_name or nm, x and x.n or "…" }, tags = tg,
        tooltip = { "production-plus.nw-cons-tooltip" } }
      nl.style.width = 210
      local v = ct.add { type = "label", caption = fmt_power(L.cons[nm]), tags = tg }
      v.style.width = 90
      v.style.horizontal_align = "right"
      local b = ct.add { type = "progressbar", value = L.d > 0 and L.cons[nm] / L.d or 0, tags = tg,
        tooltip = { "production-plus.nw-share", L.d > 0 and math.floor(L.cons[nm] / L.d * 100 + 0.5) or 0 } }
      b.style.width = 100
    end
  end)
  if nw.pole_info then el.pole.caption = nw.pole_info end
end

-- The clicked pole: wires, what it powers, the nearest pole of another network.
function PW.nw_pole_info(player, st)
  local nw = st.nw
  local pole = nw.pole
  if not (pole and pole.valid) then return end
  local wires = 0
  pcall(function()
    local c = pole.get_wire_connector(defines.wire_connector_id.pole_copper, false)
    wires = c and c.connection_count or 0
  end)
  local n, w = 0, 0
  pcall(function()
    local d = pole.prototype.get_supply_area_distance(pole.quality)
    local p = pole.position
    local cons = {}
    for _, nm in ipairs(nw.cons) do cons[nm] = true end
    for _, e in ipairs(pole.surface.find_entities_filtered { area = { { p.x - d, p.y - d }, { p.x + d, p.y + d } }, force = player.force }) do
      if cons[e.name] and e.electric_network_id == pole.electric_network_id then
        n = n + 1
        if e.status == defines.entity_status.working then w = w + PW.nw_maxw(e, false) end
      end
    end
  end)
  local near
  pcall(function()
    local p = pole.position
    for _, q in ipairs(pole.surface.find_entities_filtered { type = "electric-pole", position = p, radius = 64, force = player.force }) do
      if q.electric_network_id and not nw.subs[q.electric_network_id] then
        local d = math.sqrt((q.position.x - p.x) ^ 2 + (q.position.y - p.y) ^ 2)
        if not near or d < near.d then near = { d = d, e = q } end
      end
    end
  end)
  local info = { "", { "production-plus.nw-pole-info", pole.localised_name, wires, n, fmt_power(w) } }
  if near then
    local dx, dy = near.e.position.x - pole.position.x, near.e.position.y - pole.position.y
    local a = (math.atan2 or math.atan)(dy, dx)
    local i = math.floor((a / (2 * math.pi)) * 8 + 0.5) % 8 + 1
    info[#info + 1] = { "production-plus.nw-pole-near", PW.nw_other_name(player, st, near.e) or { "production-plus.nw-another" },
      math.floor(near.d + 0.5), PW.COMPASS[i] }
  else
    info[#info + 1] = { "production-plus.nw-pole-alone" }
  end
  nw.pole_info = info
end

---------------------------------------------------------------------------
-- The graph: generator types stacked, accumulators on top, demand as a line, the part not
-- met in red, capacity dashed, events marked. Drawn on its own graph slot.
---------------------------------------------------------------------------

---------------------------------------------------------------------------
-- Ticking, map, actions
---------------------------------------------------------------------------

function PW.nw_tick(tick)
  local open = storage.nw_open
  if not (open and next(open)) then return end
  for index in pairs(open) do
    local player = game.get_player(index)
    local f = player and player.connected and player.gui.screen.pp_netwin
    local st = get_state(index)
    if not (f and f.valid and st.nw) then
      open[index] = nil
      if player then PW.nw_close(player) end
    else
      PW.nw_scan_step(player, st)
      if (tick + index) % 30 == 0 then PW.nw_fill(player, st) end
      if (tick + index) % 60 == 0 then PW.nw_series(st.nw) end
      local ns = st.nw.ns
      if ns then
        -- (a metatable isn't saved with the game: put it back after a load)
        if getmetatable(ns) == nil then setmetatable(ns, { __index = st }) end
        graph_tick(player, ns, false)
      end
      if (tick + index) % 600 == 0 then PW.nw_pole_info(player, st) end
    end
  end
end

-- Show places on the map: centre on them and box each one for 10 s (only for you).
function PW.nw_show(player, st, pos)
  local nw = st.nw
  if not (nw and pos and #pos > 0 and nw.surface.valid) then return end
  local b = {}
  for _, p in ipairs(pos) do PW.nw_bbox(b, { x = p.x or p[1], y = p.y or p[2] }) end
  local surface = nw.surface
  pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { (b.x1 + b.x2) / 2, (b.y1 + b.y2) / 2 }, surface = surface }
  end)
  pcall(function()
    local res = player.display_resolution
    local z = math.min(res.width / (32 * ((b.x2 - b.x1) + 40)), res.height / (32 * ((b.y2 - b.y1) + 40)))
    GB.ZL.zoom(player, math.max(0.05, math.min(1, z)))
  end)
  local color = { 1, 0.78, 0.35 }
  for k, p in ipairs(pos) do
    if k > 400 then break end
    local x, y = p.x or p[1], p.y or p[2]
    for _, mode in ipairs({ "game", "chart" }) do
      pcall(function()
        rendering.draw_rectangle { color = color, width = 3, filled = false, left_top = { x - 2, y - 2 }, right_bottom = { x + 2, y + 2 },
          surface = surface, players = { player }, time_to_live = 600, render_mode = mode }
      end)
    end
  end
end

function PW.nw_click(player, st, action, tags, e)
  local nw = st.nw
  if action == "nw_close" then
    player.opened = nil
    PW.nw_close(player)
  elseif action == "nw_vanilla" then
    if nw and nw.pole.valid then
      local pole = nw.pole
      PW.nw_close(player)
      st.nw_vanilla = game.tick
      player.opened = pole
    end
  elseif action == "nw_scale" and nw then
    nw.scale = tags.scale
    st.nw_scale = tags.scale
    for sk, b in pairs(nw.el.scales) do
      if b.valid then b.enabled = sk ~= tags.scale end
    end
    if nw.ns then
      rawset(nw.ns, "scale", tags.scale)
      for _, g in pairs(nw.ns.graphs) do g.dirty, g.pan_every = true, nil end
    end
  elseif action == "nw_map" and nw then
    local r = nw.res
    if r and r.x1 then
      PW.nw_show(player, st, { { x = r.x1, y = r.y1 }, { x = r.x2, y = r.y2 } })
    end
  elseif action == "nw_prob" and nw then
    local p = nw.probs and nw.probs[tags.i]
    if p and p.pos then PW.nw_show(player, st, p.pos) end
  elseif action == "nw_cons" and nw then
    local x = nw.res and nw.res.cons[tags.name]
    if x then PW.nw_show(player, st, x.pos) end
  elseif action == "nw_ren" and nw then
    local h = nw.el.name.parent
    if nw.el.tf and nw.el.tf.valid then return end
    local ps = power_state(st)
    nw.el.name.visible = false
    nw.el.tf = h.add { type = "textfield", text = ps.names[nw.key] or "", tags = { pp = "nw_name" }, index = 1 }
    nw.el.tf.style.width = 240
    nw.el.tf.focus()
  elseif action == "nw_tab" and nw then
    local key, surface = nw.key, nw.surface
    PW.nw_close(player)
    st.kind, st.view = "power", "table"
    st.surface = surface.valid and surface.name or st.surface
    local ps = power_state(st)
    ps.pending_sel = key
    build_window(player)
  end
end

function PW.nw_named(player, st, text)
  local nw = st.nw
  if not nw then return end
  local ps = power_state(st)
  ps.names[nw.key] = text ~= "" and text or nil
  if nw.el.tf and nw.el.tf.valid then nw.el.tf.destroy() end
  nw.el.tf = nil
  nw.el.name.visible = true
  PW.nw_fill(player, st)
end

---------------------------------------------------------------------------
-- CSV export
---------------------------------------------------------------------------

local function csv_field(v)
  local s = tostring(v)
  if s:find('[,"\n]') then s = '"' .. s:gsub('"', '""') .. '"' end
  return s
end

local function export_csv(player, st)
  local lines = {}
  local function add(...)
    local parts = {}
    for i, v in ipairs({ ... }) do parts[i] = csv_field(v) end
    lines[#lines + 1] = table.concat(parts, ",")
  end
  if st.kind == "evolution" then return end
  if st.kind == "power" then
    local ps = power_state(st)
    add("network", "production_w", "demand_w", "satisfaction", "stored_j", "capacity_j", "empty_in_s")
    for _, r in ipairs(power_rows(st)) do
      local label = ps.names[r.n.key] or string.format("network at %.0f,%.0f", r.n.cx or 0, r.n.cy or 0)
      add(label, string.format("%.0f", r.p), string.format("%.0f", r.d), r.sat and string.format("%.4f", r.sat) or "",
        string.format("%.0f", r.e), string.format("%.0f", r.cap), r.tte and string.format("%.0f", r.tte) or "")
    end
  else
    if not st.raw_list then return end
    local rows = apply_quality(st.raw_list, st.panels.net.quality, st.kind)
    add("name", "display_name", "quality", "produced_per_min", "consumed_per_min", "net_per_min", "net_percent", "average_net_per_min_1h", "capacity_per_min", "net_flow_per_min")
    local sorted = {}
    for _, r in ipairs(rows) do
      if matches_search(player.index, st, r.name) then sorted[#sorted + 1] = r end
    end
    table.sort(sorted, function(a, b) return a.net < b.net end)
    for _, r in ipairs(sorted) do
      add(r.name, translated(player.index, st.kind, r.name) or r.name, r.quality or "",
        string.format("%.2f", r.p), string.format("%.2f", r.c), string.format("%.2f", r.net),
        r.p > EPS and string.format("%.2f", r.net / r.p * 100) or "", r.avg and string.format("%.2f", r.avg) or "",
        (function() local c = CAP.lookup(player, st, r) return c and string.format("%.2f", c.cap) or "" end)(),
        (function() local c = CAP.lookup(player, st, r) return c and string.format("%.2f", c.cap - r.c) or "" end)())
    end
  end
  local surface = resolve_surface(player, st)
  local where = surface and surface.name or "universe"
  local scale = st.kind == "power" and "now" or SCALE_BY_KEY[st.scale].label
  local file = string.format("production-plus/%s_%s_%s_%d.csv", where, st.kind, scale, game.tick)
  helpers.write_file(file, table.concat(lines, "\n") .. "\n", false, player.index)
  player.print { "production-plus.csv-written", file }
end


---------------------------------------------------------------------------
-- Capacity (Table view): what the force's assemblers and furnaces could make per
-- minute if they all ran. Scanned a 512x512-tile block at a time in rings around
-- the origin, only while the Table view is open, cached for 5 minutes per surface.
---------------------------------------------------------------------------

CAP.BLOCK = 512
CAP.BLOCKS_PER_TICK = 2
CAP.ENTS_PER_TICK = 150
CAP.MARGIN = 4          -- empty rings past the farthest machine before stopping
CAP.MAX_RING = 80
CAP.TTL = 18000         -- 5 minutes

function CAP.ring_block(R, i)
  if R == 0 then return 0, 0 end
  local side = 2 * R
  local k = i % (4 * side)
  if k < side then return -R + k, -R end
  k = k - side
  if k < side then return R, -R + k end
  k = k - side
  if k < side then return R - k, R end
  k = k - side
  return -R, R - k
end

-- Per recipe: products per craft (after probability), cached (prototype data only).
CAP.recipes = {}   -- prototype data only, safe to keep outside storage
function CAP.products(recipe)
  local c = CAP.recipes[recipe.name]
  if c then return c end
  c = { energy = recipe.energy > 0 and recipe.energy or 0.5, list = {} }
  for _, p in ipairs(recipe.products or {}) do
    if p.type == "item" or p.type == "fluid" then
      local amt = p.amount or (((p.amount_min or 0) + (p.amount_max or 0)) / 2)
      amt = (amt + (p.extra_count_fraction or 0)) * (p.probability or 1)
      if amt > 0 then c.list[#c.list + 1] = { kind = p.type == "item" and "items" or "fluids", name = p.name, amount = amt } end
    end
  end
  CAP.recipes[recipe.name] = c
  return c
end

function CAP.surfaces(player, st)
  if st.surface == UNIVERSE then
    local out = {}
    for _, s in pairs(game.surfaces) do
      if s.valid and s.name ~= GRAPH_SURFACE then out[#out + 1] = s end
    end
    return out
  end
  return { resolve_surface(player, st) or player.surface }
end

function CAP.fresh(force, surface)
  local c = storage.cap and storage.cap[force.name] and storage.cap[force.name][surface.name]
  return c and game.tick - c.t < CAP.TTL
end

-- One step of scanning for this player's view.
function CAP.step(player, st)
  storage.cap = storage.cap or {}
  local force = player.force
  local scan = storage.cap_scan and storage.cap_scan[force.name]
  if not scan then
    for _, s in ipairs(CAP.surfaces(player, st)) do
      if not CAP.fresh(force, s) then
        storage.cap_scan = storage.cap_scan or {}
        scan = { surface = s.name, R = 0, i = 0, last = 0, ents = {}, head = 1, acc = {} }
        storage.cap_scan[force.name] = scan
        break
      end
    end
    if not scan then return end
  end
  local surface = game.surfaces[scan.surface]
  if not (surface and surface.valid) then storage.cap_scan[force.name] = nil return end

  -- 1) find machines, a few blocks per tick
  if not scan.found then
    for _ = 1, CAP.BLOCKS_PER_TICK do
      local bx, by = CAP.ring_block(scan.R, scan.i)
      local B = CAP.BLOCK
      local ok, list = pcall(function()
        return surface.find_entities_filtered {
          area = { { bx * B - B / 2, by * B - B / 2 }, { bx * B + B / 2, by * B + B / 2 } },
          type = { "assembling-machine", "furnace" }, force = force,
        }
      end)
      if ok and list and #list > 0 then
        scan.last = scan.R
        for _, e in ipairs(list) do scan.ents[#scan.ents + 1] = e end
      end
      scan.i = scan.i + 1
      if scan.R == 0 or scan.i >= 8 * scan.R then scan.R, scan.i = scan.R + 1, 0 end
      if (scan.R > scan.last + CAP.MARGIN and scan.R > CAP.MARGIN) or scan.R > CAP.MAX_RING then
        scan.found = true
        break
      end
    end
  end

  -- 2) read machines, a bounded number per tick
  local stop = math.min(#scan.ents, scan.head + CAP.ENTS_PER_TICK - 1)
  for k = scan.head, stop do
    local e = scan.ents[k]
    scan.ents[k] = false
    if e and e.valid then
      pcall(function()
        local recipe = e.get_recipe()
        if not recipe and e.type == "furnace" then
          local pr = e.previous_recipe
          local name = pr and (pr.name and (type(pr.name) == "string" and pr.name or pr.name.name))
          recipe = name and prototypes.recipe[name]
        end
        if not recipe then return end
        local info = CAP.products(recipe)
        local per_min = (e.crafting_speed or 1) * (1 + (e.productivity_bonus or 0)) * 60 / info.energy
        local running = e.status == defines.entity_status.working
        for _, p in ipairs(info.list) do
          local key = p.kind .. "|" .. p.name
          local a = scan.acc[key]
          if not a then a = { cap = 0, n = 0, run = 0 }; scan.acc[key] = a end
          a.cap = a.cap + per_min * p.amount
          a.n = a.n + 1
          if running then a.run = a.run + 1 end
        end
      end)
    end
  end
  scan.head = stop + 1

  if scan.found and scan.head > #scan.ents then
    storage.cap[force.name] = storage.cap[force.name] or {}
    storage.cap[force.name][scan.surface] = { t = game.tick, items = scan.acc }
    storage.cap_scan[force.name] = nil
  end
end

-- Capacity for a table row: summed over the shown surfaces. nil = not scanned yet,
-- false = nothing makes it. Only for normal quality (or merged) rows.
function CAP.lookup(player, st, r)
  if r.quality and r.quality ~= "normal" then return false end
  local key = st.kind .. "|" .. r.name
  local total, n, run, any, missing = 0, 0, 0, false, false
  local fc = storage.cap and storage.cap[player.force.name]
  for _, s in ipairs(CAP.surfaces(player, st)) do
    local c = fc and fc[s.name]
    if not c then missing = true
    else
      local a = c.items[key]
      if a then total, n, run, any = total + a.cap, n + a.n, run + a.run, true end
    end
  end
  if missing and not any then return nil end
  if not any then return false end
  return { cap = total, n = n, run = run }
end

---------------------------------------------------------------------------
-- Pollution tab: Emitted / Absorbed / Net, from the game's pollution statistics.
-- Uses the same rows, graphs and refresh as Items; only the Net summary is extra.
---------------------------------------------------------------------------

PL.SUMMARY_H = 76

-- Pollution only matters on planets that have a pollutant (Nauvis: pollution, Gleba: spores).
-- Vulcanus, Fulgora, Aquilo and space platforms have none; modded planets follow their data.
function PL.relevant(surface)
  if not (surface and surface.valid) then return false end
  local ok, pt = pcall(function() return surface.pollutant_type end)
  return ok and pt ~= nil
end

function PL.build_off(parent)
  local f = parent.add { type = "frame", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  local c = f.add { type = "flow", direction = "vertical" }
  c.style.horizontally_stretchable = true
  c.style.vertically_stretchable = true
  c.style.horizontal_align = "center"
  c.style.vertical_align = "center"
  local l = c.add { type = "label", caption = { "production-plus.pollution-not-relevant" } }
  l.style.font = "heading-2"
  l.style.font_color = CLR.LABEL
end

function PL.build_summary(f, st, before)
  local box = f.add { type = "frame", style = "pp_cell", direction = "vertical", index = before.get_index_in_parent() }
  box.style.height = PL.SUMMARY_H
  box.style.horizontally_stretchable = true
  box.style.padding = { 4, 12, 4, 12 }
  local function line()
    local l = box.add { type = "flow", direction = "horizontal" }
    l.style.horizontal_spacing = 24
    return l
  end
  local a, b, c = line(), line(), line()
  st.pl_sum = {
    e = a.add { type = "label" }, a = a.add { type = "label" },
    n = b.add { type = "label" }, s = b.add { type = "label" },
    c = c.add { type = "label" }, r = c.add { type = "label" },
  }
  for _, l in pairs(st.pl_sum) do l.style.width = 240 end
end

function PL.update_summary(player, st)
  local sum = st.pl_sum
  if not (sum and sum.e and sum.e.valid) then return end
  local e, a = 0, 0
  for _, r in ipairs(st.raw_list or {}) do e, a = e + r.p, a + r.c end
  local net = e - a
  local surface = resolve_surface(player, st) or player.surface
  local ok, total = pcall(function() return surface.get_total_pollution() end)
  local function set(l, key, v, color)
    l.caption = { "", { "production-plus." .. key }, ": [font=default-bold]", v, "[/font]" }
    if color then l.style.font_color = color end
  end
  set(sum.e, "emitted", fmt_amount(e), { 0.9, 0.45, 0.4 })
  set(sum.a, "absorbed", fmt_amount(a), { 0.45, 0.8, 0.45 })
  set(sum.n, "net", fmt_net(net), math.abs(net) < 0.05 and CLR.WHITE or net > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN)
  set(sum.s, "pollution-on-surface", ok and short(total or 0) or "?")
  if sum.c and sum.c.valid then
    local c = storage.plc and storage.plc[surface.name]
    set(sum.c, "so-t-cloud", c and c.cloud and { "production-plus.so-chunks-text", PT.int(c.cloud) } or { "production-plus.ph-measuring" }, CLR.WHITE)
    -- nearest nest: from the Table view's last measurement, if there is one
    local n = st.so_nests
    local cap, col = { "production-plus.so-open-table" }, CLR.LABEL
    if n and n.s == surface.name then
      if n.inside > 0 then cap, col = { "production-plus.so-in-cloud" }, CLR.COLOR_RED
      elseif n.near then cap, col = { "production-plus.so-near-dir", n.near.r, n.near.dir }, n.near.r <= 3 and GB.STATE.warn or CLR.WHITE end
    else
      local d = PS.get(player.force, surface)
      if d and #d.in_cloud > 0 then cap, col = { "production-plus.so-in-cloud" }, CLR.COLOR_RED
      elseif d and d.near then cap, col = { "production-plus.so-near-dir", d.near.r, PT.compass(d.near.dx, d.near.dy) }, d.near.r <= 3 and GB.STATE.warn or CLR.WHITE end
    end
    set(sum.r, GB.spore_world(surface) and "so-nearest" or "so-nearest-pol", cap, col)
  end
end

-- Net graph (Columns view): the whole surface's balance. The game only keeps history
-- per source, so the totals are summed from every source's samples (PL.read_tot);
-- the graph has full history from the moment it opens.
PL.EVERY = 120

function PL.update_totals(player, st, stats)
  st.pl_tot_t = game.tick
  local surface = resolve_surface(player, st) or player.surface
  if st.pl_surface ~= surface.name then
    st.pl_surface = surface.name
    for _, g in pairs(st.graphs or {}) do if g.panel == "net" then g.sig = nil end end
  end
end

function PL.sample(st, desc) return nil end

function PL.sign_color(a, b)
  local m = (a or 0) + (b or 0)
  if m > 1e-6 then return { r = 0.95, g = 0.38, b = 0.32 } end
  if m < -1e-6 then return { r = 0.38, g = 0.85, b = 0.38 } end
  return { r = 0.7, g = 0.7, b = 0.7 }
end

function PL.cloud_sprite(surface)
  local pollutant = "pollution"
  pcall(function() if surface and surface.pollutant_type then pollutant = surface.pollutant_type.name end end)
  return pick_sprite("airborne-pollutant/" .. pollutant, "airborne-pollutant/pollution", "utility/questionmark"), pollutant
end

function PL.totdesc(sname, field, extra)
  local t = { pltot = true, pl = true, surface = sname, bkey = "pltot|" .. sname, key = "pltot|" .. sname .. "|" .. (field or 0), field = field }
  for k, v in pairs(extra or {}) do t[k] = v end
  return t
end

function PL.descs(st, g)
  local sname = st.pl_surface
  if not sname then return end
  local sig = "pl-net4|" .. sname
  if g.sig == sig then return end
  local cloud = PL.cloud_sprite(game.surfaces[sname])
  g.descs = {
    PL.totdesc(sname, 1, { sprite = pick_sprite("virtual-signal/up-arrow", "utility/questionmark"), color = { r = 0.55, g = 0.25, b = 0.22 },
      icon_scale = 0.7, icon_tint = { r = 0.9, g = 0.4, b = 0.35 } }),
    PL.totdesc(sname, 2, { sprite = pick_sprite("virtual-signal/down-arrow", "utility/questionmark"), color = { r = 0.22, g = 0.5, b = 0.24 },
      icon_scale = 0.7, icon_tint = { r = 0.4, g = 0.8, b = 0.4 } }),
    PL.totdesc(sname, 3, { sprite = cloud, color = { r = 0.9, g = 0.9, b = 0.9 }, signcolor = true, thick = true }),
  }
  g.sig, g.dirty, g.panel = sig, true, "net"
  g.signed = true
end

-- Every source on this surface that moved any pollution in the current time range.
function PL.names(stats, idx, b)
  local names, sp = {}, b.sp or {}
  b.sp = sp
  local seen = {}
  for _, s in ipairs(stats) do
    for _, set in ipairs({ s.input_counts, s.output_counts }) do
      for name in pairs(set) do
        if not seen[name] then
          seen[name] = true
          local moved = 0
          pcall(function()
            moved = s.get_flow_count { name = name, category = "input", precision_index = idx, count = true }
              + s.get_flow_count { name = name, category = "output", precision_index = idx, count = true }
          end)
          if moved > 0 then
            names[#names + 1] = name
            if sp[name] == nil then
              local proto = prototypes.entity[name]
              sp[name] = proto and proto.type == "unit-spawner" or false
            end
          end
        end
      end
    end
  end
  return names
end

-- Totals buffer: per sample { emitted, absorbed, net, absorbed by spawners } (counts).
function PL.read_tot(st, stats, b, n)
  local k
  if not b.head or n - b.head >= SAMPLES - 2 then k = SAMPLES else k = math.min(SAMPLES, n - b.head + 2) end
  if b.head == n and b.data[n] then k = math.min(k, 1) end
  local idx = defines.flow_precision_index[graph_key(st)]
  if k == SAMPLES or not b.names or n % 30 == 0 then b.names = PL.names(stats, idx, b) end
  local sp = b.sp
  for i = 1, k do
    local e, a, ab = 0, 0, 0
    for _, s in ipairs(stats) do
      for _, name in ipairs(b.names) do
        e = e + s.get_flow_count { name = name, category = "input", precision_index = idx, sample_index = i, count = true }
        local o = s.get_flow_count { name = name, category = "output", precision_index = idx, sample_index = i, count = true }
        a = a + o
        if sp[name] then ab = ab + o end
      end
    end
    b.data[n - i + 1] = { e, a, e - a, ab }
  end
  if b.head then
    for m = b.head - SAMPLES - SMOOTH - GROUP - k, n - SAMPLES - SMOOTH - GROUP - 1 do b.data[m] = nil end
  end
  b.head = n
end

---------------------------------------------------------------------------
-- Cloud history (0.3.2): what the game doesn't keep. Every 2 s the mod records,
-- per planet with a pollutant: pollution on the surface, how many chunks the cloud
-- covers, and how many spawners sit in it. Cloud size comes from a background pass
-- over the surface's chunks (a few hundred per tick). Enemy groups that set off
-- are logged too. Before recording starts, "on surface" is estimated backwards
-- from today's total and the game's per-source statistics.
---------------------------------------------------------------------------

PL.CHUNKS_PER_TICK = 240   -- chunks read per tick while the Pollution tab or a pollution overlay is open
PL.TRICKLE = 30            -- the same, while nobody looks
PL.SPAWNER_COST = 6        -- a polluted chunk also counts its spawners: weigh it as this many chunks
PL.PASS_GAP = 600          -- ticks between the end of one cloud pass and the next
PL.ATTACKS_KEEP = 3000
PL.STRIP = { H = 92, LAST_H = 116, LABEL_W = 230 }

function PL.pack(x, y) return (x + 32768) * 65536 + (y + 32768) end
function PL.unpack(v) local x = math.floor(v / 65536); return x - 32768, v - x * 65536 - 32768 end

function PL.tracked(surface)
  return surface and surface.valid and surface.name ~= GRAPH_SURFACE and not surface.platform and PL.relevant(surface)
end

function PL.cstate(surface)
  storage.plc = storage.plc or {}
  local c = storage.plc[surface.name]
  if not c then
    c = { i = 1, n = 0, ins = 0, next_t = 0 }
    storage.plc[surface.name] = c
  end
  if not c.list then
    -- one-off: every generated chunk, packed; kept up to date by on_chunk_generated
    local list = {}
    for ch in surface.get_chunks() do list[#list + 1] = PL.pack(ch.x, ch.y) end
    c.list, c.i, c.n, c.ins = list, 1, 0, 0
  end
  return c
end

function PL.spawner_total(surface, c)
  if c.sp_t and game.tick - c.sp_t < 18000 then return c.sp_total end
  local n = 0
  pcall(function() n = surface.count_entities_filtered { type = "unit-spawner" } end)
  c.sp_total, c.sp_t = n, game.tick
  return n
end

PL.POS = { 0, 0 }   -- reused for every chunk read
function PL.bg(tick)
  local budget = GB.W.pollution and PL.CHUNKS_PER_TICK or PL.TRICKLE
  local pos = PL.POS
  for _, surface in pairs(game.surfaces) do
    if budget <= 0 then return end
    if PL.tracked(surface) then
      local c = PL.cstate(surface)
      if c.sp_due and GB.rare() then
        c.sp_due = nil
        GB.prof("  pollution spawner total", PL.spawner_total, surface, c)
      end
      if tick >= c.next_t then
        local list = c.list
        while budget > 0 and c.i <= #list do
          local cx, cy = PL.unpack(list[c.i])
          c.i = c.i + 1
          budget = budget - 1
          pos[1], pos[2] = cx * 32 + 16, cy * 32 + 16
          local p = surface.get_pollution(pos) or 0
          if p > 0 then
            c.n = c.n + 1
            budget = budget - PL.SPAWNER_COST
            local k = 0
            pcall(function()
              k = surface.count_entities_filtered { area = { { cx * 32, cy * 32 }, { cx * 32 + 31.99, cy * 32 + 31.99 } }, type = "unit-spawner" }
            end)
            c.ins = c.ins + k
          end
        end
        if budget < PL.CHUNKS_PER_TICK - 1 and not GB.W.pollution then c.slow = true end
        if c.i > #list then
          c.cloud, c.inside, c.done_t = c.n, c.ins, tick
          c.last_slow, c.slow = c.slow, nil
          if not (c.sp_t and game.tick - c.sp_t < 18000) then c.sp_due = true end
          c.i, c.n, c.ins = 1, 0, 0
          c.next_t = tick + PL.PASS_GAP
          c.first_t = c.first_t or tick
        end
      end
    end
  end
end

function PL.chunk_generated(e)
  local c = storage.plc and e.surface and e.surface.valid and storage.plc[e.surface.name]
  if c and c.list then c.list[#c.list + 1] = PL.pack(e.position.x, e.position.y) end
end

function PL.chunk_deleted(e)
  local s = game.get_surface(e.surface_index)
  local c = s and storage.plc and storage.plc[s.name]
  if c then c.list = nil end
end

-- Recorded every EV.EVERY ticks, on the same scales as evolution.
function PL.record(tick)
  storage.plh = storage.plh or {}
  for _, s in pairs(game.surfaces) do
    if PL.tracked(s) then
      local ok, total = pcall(function() return s.get_total_pollution() end)
      local c = storage.plc and storage.plc[s.name]
      local rec = storage.plh[s.name]
      if ok and total and (total > 0 or rec) then
        if not rec then rec = { since = tick }; storage.plh[s.name] = rec end
        local v = { total, c and c.cloud, c and c.inside }
        for _, key in ipairs(EV.SCALES) do
          local t = TICKS_PER_SAMPLE[key]
          if tick % t == 0 then
            local ring = rec[key]
            if not ring then ring = {}; rec[key] = ring end
            local n = tick / t
            ring[n] = v
            ring[n - EV.KEEP] = nil
          end
        end
      end
    end
  end
end

function PL.group_set_off(e)
  local g = e.group
  if not (g and g.valid) then return end
  local surface, pos, n, force
  pcall(function() surface, pos, force = g.surface, g.position, g.force end)
  if not (surface and pos and PL.tracked(surface)) then return end
  if force and #force.players > 0 then return end
  local mix = {}
  pcall(function()
    n = #g.members
    for _, u in ipairs(g.members) do mix[u.name] = (mix[u.name] or 0) + 1 end
  end)
  storage.pla = storage.pla or {}
  local list = storage.pla[surface.name]
  if not list then list = {}; storage.pla[surface.name] = list end
  list[#list + 1] = { t = game.tick, x = pos.x, y = pos.y, n = n or 0, m = mix }
  if #list > PL.ATTACKS_KEEP then table.remove(list, 1) end
end

-- Recorded / estimated history for one strip.
function PL.read_hist(st, stats, desc, b, n)
  local rec = storage.plh and storage.plh[desc.surface]
  local ring = rec and rec[graph_key(st)]
  local lo = n - SAMPLES - SMOOTH - GROUP
  b.data = {}
  b.head = n
  if desc.what == "cloud" then
    for m = lo, n do
      local v = ring and ring[m]
      if v and v[2] then b.data[m] = { v[2], v[3] } end
    end
    b.first = nil
    for m = lo, n do if b.data[m] then b.first = m break end end
    return
  end
  -- on surface: recorded where we have it, estimated before that
  local first
  for m = lo, n do
    local v = ring and ring[m]
    if v then
      b.data[m] = { v[1], nil }
      first = first or m
    end
  end
  b.first = first
  local S, start = nil, first
  if first then S = ring[first][1] else
    local surface = game.surfaces[desc.surface]
    pcall(function() S = surface.get_total_pollution() end)
    start = n
  end
  if not S then return end
  local td = PL.totdesc(desc.surface)
  read_buffer(st, stats, td, n)
  local tb = buffers(st)[td.bkey]
  local d0 = b.data[start] or {}
  d0[2] = S
  b.data[start] = d0
  b.est = false
  for m = start - 1, lo, -1 do
    local d = tb and tb.data[m + 1]
    if not d then break end
    S = math.max(0, S - d[3])
    b.data[m] = { nil, S }
    b.est = true
  end
end

function PL.draw_marks(st, g, o, qh, surface, players)
  local list = storage.pla and storage.pla[g.attacks]
  g.marks = g.marks or {}
  local per = tps(st) * GROUP
  local first_q = qh - POINTS + 1
  -- drop marks that scrolled off
  for t, mk in pairs(g.marks) do
    if t / per < first_q then
      for _, obj in ipairs(mk) do if obj.valid then obj.destroy() end end
      g.marks[t] = nil
    end
  end
  if not list then return end
  local y0, y1 = M_TOP, gh(g) - gmb(g)
  for i = #list, 1, -1 do
    local a = list[i]
    local q = a.t / per
    if q < first_q then break end
    if not g.marks[a.t] and q <= qh + 1 then
      local x = world_x(g, o, q)
      local line = rendering.draw_line { color = { r = 0.6, g = 0.18, b = 0.16, a = 0.6 }, width = 1,
        from = { x, o.y + y0 * PX }, to = { x, o.y + y1 * PX }, surface = surface, players = players }
      local dot = rendering.draw_circle { color = { r = 0.95, g = 0.3, b = 0.28 }, radius = 3.5 * PX, filled = true,
        target = { x, o.y + (y0 + 4) * PX }, surface = surface, players = players }
      g.marks[a.t] = { line, dot }
    end
  end
end

-- How much pollution one attacker costs to send, averaged over what the spawners
-- here make at the current evolution.
function PL.cost(surface, pollutant)
  storage.pl_cost = storage.pl_cost or {}
  local c = storage.pl_cost[surface.name]
  if c and game.tick - c.t < 3600 then return c.v end
  local e = EV.read(surface) or 0
  local sum, wsum = 0, 0
  local spawners = {}
  pcall(function() spawners = prototypes.get_entity_filtered { { filter = "type", type = "unit-spawner" } } end)
  for _, sp in pairs(spawners) do
    for _, ru in ipairs(sp.result_units or {}) do
      local pts = {}
      for _, pt in ipairs(ru.spawn_points or {}) do pts[#pts + 1] = { evolution_factor = EV.pev(pt), weight = EV.pw(pt) } end
      local w = EV.weight(pts, e)
      local up = prototypes.entity[ru.unit]
      local cost
      pcall(function()
        local t = up.absorptions_to_join_attack
        cost = t and t[pollutant]
      end)
      if not cost then pcall(function() cost = up.pollution_to_join_attack end) end
      if w > 0 and cost and cost > 0 then sum, wsum = sum + w * cost, wsum + w end
    end
  end
  local v = wsum > 0 and sum / wsum or nil
  storage.pl_cost[surface.name] = { t = game.tick, v = v }
  return v
end

-- Table view graph: three strips on one time axis.
function PL.strips_build(f, player, st, surface)
  local W = TG.TABLE_W - PL.STRIP.LABEL_W - 16
  local v = { strips = {} }
  local defs = {
    { slot = 4, key = "surface" }, { slot = 5, key = "cloud" }, { slot = 6, key = "spawners", last = true },
  }
  for _, d in ipairs(defs) do
    local row = f.add { type = "flow", direction = "horizontal" }
    row.style.horizontal_spacing = 0
    row.style.vertical_align = "top"
    local h = d.last and PL.STRIP.LAST_H or PL.STRIP.H
    local lab = row.add { type = "flow", direction = "vertical" }
    lab.style.width = PL.STRIP.LABEL_W
    lab.style.height = h
    lab.style.vertical_spacing = 0
    lab.style.padding = { 4, 8, 0, 14 }
    local s = { name = lab.add { type = "label", caption = { "production-plus.ph-" .. d.key }, tooltip = { "production-plus.ph-" .. d.key .. "-tooltip" } } }
    s.name.style.font_color = { 0.75, 0.75, 0.75 }
    s.val = lab.add { type = "label", style = "caption_label", caption = "…" }
    if d.key == "cloud" then
      local fl = lab.add { type = "flow", direction = "horizontal" }
      fl.style.horizontal_spacing = 8
      s.name2 = fl.add { type = "label", caption = { "production-plus.ph-inside" }, tooltip = { "production-plus.pt-inside-tooltip" } }
      s.name2.style.font_color = { 0.75, 0.75, 0.75 }
      s.val2 = fl.add { type = "label", style = "caption_label", caption = "…" }
    end
    s.sub = lab.add { type = "label", caption = "" }
    s.sub.style.font_color = { 0.6, 0.6, 0.6 }
    if d.key == "spawners" then
      local fl = lab.add { type = "flow", direction = "horizontal" }
      fl.style.vertical_align = "center"
      fl.style.top_margin = 2
      s.last = fl.add { type = "label", caption = "" }
      s.last.style.font_color = { 0.75, 0.75, 0.75 }
      s.go = fl.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/search_icon", "utility/questionmark"),
        tooltip = { "production-plus.ph-last-tooltip" }, tags = { pp = "ph_attack" } }
      s.go.style.size = 24
      s.go.visible = false
    end
    add_camera(row, player, st, d.slot, "pl-" .. d.key, W, h, (not d.last) and 6 or nil)
    local g = st.graphs[d.slot]
    g.no_x = not d.last
    g.range = not d.last
    v.strips[d.key] = s
  end
  st.ph_view = v
  PL.strip_descs(st, surface.name)
end

function PL.strip_descs(st, sname)
  local cloud, pollutant = PL.cloud_sprite(game.surfaces[sname])
  local g1, g2, g3 = st.graphs[4], st.graphs[5], st.graphs[6]
  if g1 then
    g1.signed = false
    g1.descs = {
      { custom = true, ph = true, pl = true, raw = true, what = "surface", surface = sname, bkey = "ph|surface|" .. sname, key = "ph-est", field = 2,
        color = { r = 0.75, g = 0.5, b = 0.25 }, dash = true, sprite = cloud },
      { custom = true, ph = true, pl = true, raw = true, what = "surface", surface = sname, bkey = "ph|surface|" .. sname, key = "ph-rec", field = 1,
        color = { r = 0.95, g = 0.65, b = 0.25 }, sprite = cloud },
    }
    g1.sig, g1.dirty = "ph1|" .. sname, true
  end
  if g2 then
    g2.signed = false
    g2.descs = {
      { custom = true, ph = true, pl = true, raw = true, what = "cloud", surface = sname, bkey = "ph|cloud|" .. sname, key = "ph-cloud", field = 1,
        color = { r = 0.55, g = 0.5, b = 0.9 }, sprite = cloud },
      { custom = true, ph = true, pl = true, raw = true, what = "cloud", surface = sname, bkey = "ph|cloud|" .. sname, key = "ph-inside", field = 2,
        color = { r = 0.95, g = 0.3, b = 0.28 }, own = true, sprite = pick_sprite("entity/biter-spawner", "utility/questionmark") },
    }
    g2.sig, g2.dirty = "ph2|" .. sname, true
  end
  if g3 then
    g3.signed = false
    g3.attacks = sname
    g3.descs = {
      PL.totdesc(sname, 4, { color = { r = 0.85, g = 0.4, b = 0.25 }, sprite = pick_sprite("entity/biter-spawner", "utility/questionmark") }),
    }
    g3.sig, g3.dirty, g3.panel = "ph3|" .. sname, true, "pl-spawners"
  end
end

function PL.ago(ticks)
  local m = math.floor(ticks / 3600)
  if m < 1 then return { "production-plus.ph-ago-now" } end
  if m < 120 then return { "production-plus.ph-ago-m", m } end
  return { "production-plus.ph-ago-h", math.floor(m / 60) }
end

-- Left-hand labels and the one-line assessment. E/A/net/sp in /m from the sources list.
function PL.strips_refresh(player, st, surface, E, A, sp_abs, data)
  local v = st.ph_view
  if not (v and v.strips and v.strips.surface.val.valid) then return end
  if v.surface ~= surface.name then
    v.surface = surface.name
    PL.strip_descs(st, surface.name)
  end
  local S = v.strips
  local net = E - A
  local bufs = buffers(st)
  local ok, total = pcall(function() return surface.get_total_pollution() end)
  S.surface.val.caption = ok and short(total or 0) or "?"
  local hb = bufs["ph|surface|" .. surface.name]
  S.surface.sub.caption = (hb and hb.est) and { "production-plus.ph-estimated" } or ""

  local c = storage.plc and storage.plc[surface.name]
  if c and c.cloud then
    S.cloud.val.caption = { "production-plus.ph-chunks", PT.int(c.cloud) }
    local tot = c.sp_total or 0
    S.cloud.val2.caption = { "production-plus.pt-inside-n", c.inside, tot }
    S.cloud.val2.style.font_color = c.inside > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN
  else
    S.cloud.val.caption = { "production-plus.ph-measuring" }
    S.cloud.val2.caption = "…"
  end
  local rec = storage.plh and storage.plh[surface.name]
  local cb = bufs["ph|cloud|" .. surface.name]
  local lo = math.floor(game.tick / tps(st)) - SAMPLES
  if rec and rec.since and (not cb or not cb.first or cb.first > lo) then
    S.cloud.sub.caption = { "production-plus.ph-recording", PL.ago(game.tick - rec.since) }
  elseif c and c.done_t then
    -- how old the cloud count is; after a slow pass (nobody looking) a full-rate one is under way
    local age = { "production-plus.ph-cloud-age", PL.ago(game.tick - c.done_t) }
    S.cloud.sub.caption = c.last_slow and { "production-plus.age-refreshing", age } or age
  else
    S.cloud.sub.caption = ""
  end

  S.spawners.val.caption = fmt_amount(sp_abs)
  S.spawners.val.style.font_color = sp_abs > 0.05 and CLR.COLOR_RED or CLR.WHITE
  local _, pollutant = PL.cloud_sprite(surface)
  local cost = PL.cost(surface, pollutant)
  local biters = (cost and sp_abs > 0.05) and sp_abs / cost or nil
  S.spawners.sub.caption = biters and { "production-plus.ph-biters", string.format(biters >= 10 and "%.0f" or "%.1f", biters) } or ""
  local list = storage.pla and storage.pla[surface.name]
  local last = list and list[#list]
  local hour = 0
  if list then
    for i = #list, 1, -1 do
      if game.tick - list[i].t > 216000 then break end
      hour = hour + 1
    end
  end
  if last then
    S.spawners.last.caption = { "production-plus.ph-last", PL.ago(game.tick - last.t) }
    S.spawners.go.visible = true
    S.spawners.go.tags = { pp = "ph_attack", x = last.x, y = last.y, s = surface.name }
  else
    S.spawners.last.caption = { "production-plus.ph-last-none" }
    S.spawners.go.visible = false
  end

  -- assessment
  local parts, sev = {}, 0
  local function add(p) if #parts < 5 then parts[#parts + 1] = p end end
  if net > 0.5 then add({ "production-plus.ph-a-growing", fmt_net(net) }); sev = math.max(sev, 1)
  elseif net < -0.5 then add({ "production-plus.ph-a-shrinking", fmt_net(net) })
  else add({ "production-plus.ph-a-stable" }) end
  local inside = c and c.inside
  if inside == nil and data then inside = #data.in_cloud end
  if inside and inside > 0 then add({ "production-plus.ph-a-nests", inside }); sev = math.max(sev, 1)
  elseif inside == 0 then add({ "production-plus.ph-a-outside" }) end
  if data and data.near then
    add({ "production-plus.ph-a-next", data.near.r, PT.compass(data.near.dx, data.near.dy) })
    if data.near.r <= 2 and net > 0 then sev = math.max(sev, 1) end
  end
  if sp_abs > 0.05 then
    add(biters and { "production-plus.ph-a-pressure", string.format(biters >= 10 and "%.0f" or "%.1f", biters) } or { "production-plus.ph-a-pressure-raw" })
    if net > 0 then sev = 2 end
  else
    add({ "production-plus.ph-a-quiet" })
  end
  if hour > 0 then add({ "production-plus.ph-a-groups", hour }); sev = 2 end
  local cap = { "" }
  for i, p in ipairs(parts) do
    if i > 1 then cap[#cap + 1] = "  ·  " end
    cap[#cap + 1] = p
  end
  v.assess.caption = cap
  v.assess.style.font_color = sev == 2 and CLR.COLOR_RED or sev == 1 and { 1, 0.8, 0.35 } or CLR.COLOR_GREEN
end

-- Pollution sources aren't in the startup translation list (that's items and fluids):
-- translate the ones that show up, once, for search.
function PL.translate(player, rows)
  local done = storage.tr and storage.tr[player.index]
  if not done then return end
  storage.tr_ids = storage.tr_ids or {}
  storage.tr_ids[player.index] = storage.tr_ids[player.index] or {}
  local strings, keys = {}, {}
  for _, r in ipairs(rows) do
    local k = tr_key("pollution", r.name)
    if done[k] == nil then
      local proto = KIND.proto("pollution", r.name)
      done[k] = string.lower(r.name)   -- until the translation arrives
      if proto then
        strings[#strings + 1] = proto.localised_name
        keys[#keys + 1] = k
      end
    end
  end
  if #strings > 0 then
    local ids = player.request_translations(strings)
    for i, id in ipairs(ids or {}) do storage.tr_ids[player.index][id] = keys[i] end
  end
end

---------------------------------------------------------------------------
-- Pollution Table view (0.2.5): where the pollution comes from, which products
-- cause it, and how it reaches the enemy. Building counts, map clusters, products
-- and spawners come from one scan (PS) that runs only while this view is open,
-- spread over ticks and cached for 5 minutes per force and surface.
---------------------------------------------------------------------------

PS.BLOCK = 512
PS.BLOCKS_PER_TICK = 2
PS.ENTS_PER_TICK = 150
PS.SPAWNERS_PER_TICK = 10
PS.NEAR = 8            -- chunks searched around a spawner for the edge of the cloud
PS.CELL = 32           -- tiles; buildings in touching cells form one map cluster
PS.TTL = 18000         -- 5 minutes

function PS.run_key(force, surface) return force.name .. "|" .. surface.name end

function PS.get(force, surface)
  return storage.pscan and storage.pscan[force.name] and storage.pscan[force.name][surface.name]
end

function PS.fresh(force, surface)
  local c = PS.get(force, surface)
  return c and game.tick - c.t < PS.TTL
end

function PS.scanning(force, surface)
  return storage.pscan_run and storage.pscan_run[PS.run_key(force, surface)] ~= nil
end

-- What a building makes: the recipe's main product, the mined resource, or a boiler's steam.
function PS.product(e)
  local t = e.type
  if t == "assembling-machine" or t == "furnace" or t == "rocket-silo" then
    local recipe = e.get_recipe()
    if not recipe and t == "furnace" then
      local pr = e.previous_recipe
      local name = pr and (pr.name and (type(pr.name) == "string" and pr.name or pr.name.name))
      recipe = name and prototypes.recipe[name]
    end
    if not recipe then return nil end
    local mp = recipe.main_product
    if mp and (mp.type == "item" or mp.type == "fluid") then
      return (mp.type == "item" and "items" or "fluids") .. "|" .. mp.name
    end
    local p = CAP.products(recipe).list[1]
    return p and (p.kind .. "|" .. p.name)
  elseif t == "mining-drill" then
    local res = e.mining_target
    if res and res.valid then
      local mp = res.prototype.mineable_properties
      local p = mp and mp.products and mp.products[1]
      if p then return (p.type == "fluid" and "fluids" or "items") .. "|" .. p.name end
    end
  elseif t == "boiler" then
    local fb = e.fluidbox
    for i = #fb, 1, -1 do
      local f = fb[i]
      if f then return "fluids|" .. f.name end
    end
  end
  return nil
end

function PS.read_entity(scan, e)
  local n = e.name
  local s = scan.src[n]
  if not s then s = { n = 0, run = 0, wr = 0, wa = 0, cells = {} }; scan.src[n] = s end
  -- weight: modules change how much one building pollutes
  local w = 1
  pcall(function()
    w = math.max(0.2, 1 + (e.consumption_bonus or 0)) * math.max(0.2, 1 + (e.pollution_bonus or 0))
  end)
  local running = e.status == defines.entity_status.working
  s.n, s.wa = s.n + 1, s.wa + w
  if running then s.run, s.wr = s.run + 1, s.wr + w end

  local bb = e.bounding_box
  local cx, cy = math.floor(e.position.x / PS.CELL), math.floor(e.position.y / PS.CELL)
  local ck = cx .. "," .. cy
  local c = s.cells[ck]
  if not c then
    c = { x = cx, y = cy, n = 0, x1 = bb.left_top.x, y1 = bb.left_top.y, x2 = bb.right_bottom.x, y2 = bb.right_bottom.y }
    s.cells[ck] = c
  else
    c.x1, c.y1 = math.min(c.x1, bb.left_top.x), math.min(c.y1, bb.left_top.y)
    c.x2, c.y2 = math.max(c.x2, bb.right_bottom.x), math.max(c.y2, bb.right_bottom.y)
  end
  c.n = c.n + 1
  if running then c.wr = (c.wr or 0) + w end

  local pk = PS.product(e)
  if pk then
    local p = scan.prod[pk]
    if not p then p = {}; scan.prod[pk] = p end
    local pn = p[n]
    if not pn then pn = { wr = 0, wa = 0 }; p[n] = pn end
    pn.wa = pn.wa + w
    if running then pn.wr = pn.wr + w end
  end
end

-- Is this chunk inside the cloud? Remembered for the rest of the scan.
function PS.polluted(surface, scan, cx, cy)
  local k = cx .. "," .. cy
  local v = scan.memo[k]
  if v == nil then
    v = false
    pcall(function() v = surface.get_pollution({ cx * 32 + 16, cy * 32 + 16 }) > 0 end)
    scan.memo[k] = v
  end
  return v
end

function PS.check_spawner(surface, scan, sp)
  local cx, cy = math.floor(sp.x / 32), math.floor(sp.y / 32)
  if PS.polluted(surface, scan, cx, cy) then
    scan.in_cloud[#scan.in_cloud + 1] = sp
    return
  end
  local best = scan.near and scan.near.r or PS.NEAR + 1
  for r = 1, math.min(PS.NEAR, best - 1) do
    for dx = -r, r do
      for dy = -r, r do
        if (dx == -r or dx == r or dy == -r or dy == r) and PS.polluted(surface, scan, cx + dx, cy + dy) then
          scan.near = { r = r, x = sp.x, y = sp.y, dx = -dx, dy = -dy }   -- where the spawner is, seen from the cloud
          return
        end
      end
    end
  end
end

function PS.step(player, st)
  local force = player.force
  local surface = resolve_surface(player, st) or player.surface
  if not (surface and surface.valid) then return end
  storage.pscan = storage.pscan or {}
  storage.pscan_run = storage.pscan_run or {}
  local rk = PS.run_key(force, surface)
  local scan = storage.pscan_run[rk]
  if not scan then
    if PS.fresh(force, surface) or not st.raw_list then return end
    local names = {}
    for _, r in ipairs(st.raw_list) do
      if r.p > EPS and prototypes.entity[r.name] then names[#names + 1] = r.name end
    end
    scan = { surface = surface.name, names = names, R = 0, i = 0, last = 0, ents = {}, head = 1,
      sp = {}, sphead = 1, src = {}, prod = {}, memo = {}, in_cloud = {} }
    storage.pscan_run[rk] = scan
  end

  -- 1) find buildings and spawners, a few blocks per tick
  if not scan.found then
    for _ = 1, PS.BLOCKS_PER_TICK do
      local bx, by = CAP.ring_block(scan.R, scan.i)
      local B = PS.BLOCK
      local area = { { bx * B - B / 2, by * B - B / 2 }, { bx * B + B / 2, by * B + B / 2 } }
      local any = false
      if #scan.names > 0 then
        local ok, list = pcall(function()
          return surface.find_entities_filtered { area = area, name = scan.names, force = force }
        end)
        if ok and list and #list > 0 then
          any = true
          for _, e in ipairs(list) do scan.ents[#scan.ents + 1] = e end
        end
      end
      local ok2, sps = pcall(function() return surface.find_entities_filtered { area = area, type = "unit-spawner" } end)
      if ok2 and sps then
        for _, s in ipairs(sps) do
          if s.force.name ~= force.name then
            local p = s.position
            if force.is_chunk_charted(surface, { math.floor(p.x / 32), math.floor(p.y / 32) }) then
              any = true
              scan.sp[#scan.sp + 1] = { x = p.x, y = p.y, name = s.name }
            end
          end
        end
      end
      if any then scan.last = scan.R end
      scan.i = scan.i + 1
      if scan.R == 0 or scan.i >= 8 * scan.R then scan.R, scan.i = scan.R + 1, 0 end
      if (scan.R > scan.last + CAP.MARGIN and scan.R > CAP.MARGIN) or scan.R > CAP.MAX_RING then
        scan.found = true
        break
      end
    end
  end

  -- 2) read buildings, a bounded number per tick
  local stop = math.min(#scan.ents, scan.head + PS.ENTS_PER_TICK - 1)
  for k = scan.head, stop do
    local e = scan.ents[k]
    scan.ents[k] = false
    if e and e.valid then pcall(PS.read_entity, scan, e) end
  end
  scan.head = stop + 1

  -- 3) spawners: inside the cloud, or how far from its edge
  if scan.found and scan.head > #scan.ents then
    local list = scan.sp
    local stop2 = math.min(#list, scan.sphead + PS.SPAWNERS_PER_TICK - 1)
    for k = scan.sphead, stop2 do PS.check_spawner(surface, scan, list[k]) end
    scan.sphead = stop2 + 1
    if scan.sphead > #list then
      storage.pscan[force.name] = storage.pscan[force.name] or {}
      storage.pscan[force.name][surface.name] = { t = game.tick, src = scan.src, prod = scan.prod,
        in_cloud = scan.in_cloud, near = scan.near, total = #list, sp = list }
      storage.pscan_run[rk] = nil
    end
  end
end

-- Clusters of one building type, from the scan's map cells (no search on click).
function PS.clusters(s)
  local cells = s.cells
  local clusters, seen = {}, {}
  for k, c in pairs(cells) do
    if not seen[k] then
      local cl = { count = 0 }
      local stack = { c }
      seen[k] = true
      while #stack > 0 do
        local cur = table.remove(stack)
        cl.count = cl.count + cur.n
        cl.wr = (cl.wr or 0) + (cur.wr or 0)
        if not cl.x1 then
          cl.x1, cl.y1, cl.x2, cl.y2 = cur.x1, cur.y1, cur.x2, cur.y2
        else
          cl.x1, cl.y1 = math.min(cl.x1, cur.x1), math.min(cl.y1, cur.y1)
          cl.x2, cl.y2 = math.max(cl.x2, cur.x2), math.max(cl.y2, cur.y2)
        end
        for dx = -1, 1 do
          for dy = -1, 1 do
            local nk = (cur.x + dx) .. "," .. (cur.y + dy)
            if cells[nk] and not seen[nk] then
              seen[nk] = true
              stack[#stack + 1] = cells[nk]
            end
          end
        end
      end
      clusters[#clusters + 1] = cl
    end
  end
  table.sort(clusters, function(a, b)
    if a.count ~= b.count then return a.count > b.count end
    if a.x1 ~= b.x1 then return a.x1 < b.x1 end
    return a.y1 < b.y1
  end)
  return clusters
end

function PT.focus(player, surface, x1, y1, x2, y2, pad)
  pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { (x1 + x2) / 2, (y1 + y2) / 2 }, surface = surface }
  end)
  pcall(function()
    local res = player.display_resolution
    local w, h = (x2 - x1) + pad, (y2 - y1) + pad
    local z = math.min(res.width / (32 * w), res.height / (32 * h))
    GB.ZL.zoom(player, math.max(0.05, math.min(1, z)))
  end)
end

-- Map button on a source row: outline every cluster of that building, centre on one;
-- clicking again moves to the next (biggest first).
function PT.find(player, st, name)
  local surface = resolve_surface(player, st) or player.surface
  local data = PS.get(player.force, surface)
  local s = data and data.src[name]
  local proto = prototypes.entity[name]
  local label = proto and proto.localised_name or name
  local clusters = s and PS.clusters(s) or {}
  if #clusters == 0 then
    player.print { "production-plus.pt-none-found", label }
    return
  end
  GR.ov_from_window(player, st, "pollution", surface, GR.ov_pollution_groups(data, surface), function(g) return g.src == name end)
end

-- "Show on map" in Enemy contact: every enemy base (cluster of spawners) with at least
-- one spawner in your pollution, as one circle around the whole base.
PT.BASE_LINK = 24   -- spawners closer than this (tiles) belong to the same base

function PT.bases(data)
  local polluted = {}
  for _, sp in ipairs(data.in_cloud or {}) do polluted[sp.x .. "," .. sp.y] = true end
  local all = data.sp or data.in_cloud or {}
  local L = PT.BASE_LINK
  local cells = {}
  for i, sp in ipairs(all) do
    local k = math.floor(sp.x / L) .. "," .. math.floor(sp.y / L)
    cells[k] = cells[k] or {}
    table.insert(cells[k], i)
  end
  local seen, bases = {}, {}
  for i0 in ipairs(all) do
    if not seen[i0] then
      seen[i0] = true
      local stack, members = { i0 }, {}
      while #stack > 0 do
        local i = table.remove(stack)
        members[#members + 1] = all[i]
        local a = all[i]
        local cx, cy = math.floor(a.x / L), math.floor(a.y / L)
        for dx = -1, 1 do
          for dy = -1, 1 do
            for _, j in ipairs(cells[(cx + dx) .. "," .. (cy + dy)] or {}) do
              if not seen[j] then
                local b = all[j]
                if (a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 <= L * L then seen[j] = true; stack[#stack + 1] = j end
              end
            end
          end
        end
      end
      local inside = 0
      local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
      for _, m in ipairs(members) do
        if polluted[m.x .. "," .. m.y] then inside = inside + 1 end
        x1, y1, x2, y2 = math.min(x1, m.x), math.min(y1, m.y), math.max(x2, m.x), math.max(y2, m.y)
      end
      if inside > 0 then
        local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
        local r = 0
        for _, m in ipairs(members) do r = math.max(r, math.sqrt((m.x - cx) ^ 2 + (m.y - cy) ^ 2)) end
        bases[#bases + 1] = { x = cx, y = cy, r = r + 12, count = #members, inside = inside }
      end
    end
  end
  table.sort(bases, function(a, b)
    if a.inside ~= b.inside then return a.inside > b.inside end
    if a.count ~= b.count then return a.count > b.count end
    return a.x < b.x
  end)
  return bases
end

function PT.show_spawners(player, st)
  local surface = resolve_surface(player, st) or player.surface
  local data = PS.get(player.force, surface)
  if not data then return end
  local bases = PT.bases(data)
  if #bases == 0 then return end
  GR.ov_from_window(player, st, "bases", surface, bases, function() return true end)
end

-- Layout --------------------------------------------------------------------

PT.ROW_H = 40
PT.SHARE_LBL = 70
PT.COLS = {
  src = {
    { col = "name", key = "pt-building" },
    { col = "n", key = "pt-count", w = 120 },
    { col = "emit", key = "pt-emitted", w = 150 },
    { col = "share", key = "pt-share", w = 300, tip = "pt-share-tooltip" },
    { col = "per", key = "pt-per-building", w = 150 },
    { col = "find", w = 40, nosort = true },
  },
  prod = {
    { col = "name", key = "item" },
    { col = "made", key = "pt-made", w = 150 },
    { col = "pol", key = "pt-pollution", w = 150, tip = "pt-pollution-tooltip" },
    { col = "per", key = "pt-per-1000", w = 170, tip = "pt-per-1000-tooltip" },
    { col = "share", key = "pt-share", w = 300, tip = "pt-share-tooltip" },
  },
}
PT.DEFAULT_SORT = { src = { col = "emit", asc = false }, prod = { col = "pol", asc = false } }

function PT.widths(cols)
  local used = 0
  for _, c in ipairs(cols) do used = used + (c.w or 0) end
  local out = {}
  for i, c in ipairs(cols) do out[i] = c.w or (TG.ROW_INNER_W - used - (#cols - 1) * TG.COL_GAP) end
  return out
end

function PT.sort_state(st, tbl)
  st.ptsort = st.ptsort or {}
  local s = st.ptsort[tbl]
  if type(s) ~= "table" or type(s.col) ~= "string" then
    s = { col = PT.DEFAULT_SORT[tbl].col, asc = PT.DEFAULT_SORT[tbl].asc }
    st.ptsort[tbl] = s
  end
  return s
end

function PT.int(n)
  local s = string.format("%d", math.floor(n + 0.5))
  return (s:reverse():gsub("(%d%d%d)", "%1,"):reverse():gsub("^,", ""))
end

function PT.compass(dx, dy)
  local a = (math.atan2 or math.atan)(dy, dx)   -- y grows south
  local i = math.floor((a / (2 * math.pi)) * 8 + 0.5) % 8 + 1
  return PW.COMPASS[i]
end

function PT.caption(parent, key, sub)
  local fl = parent.add { type = "flow", direction = "horizontal" }
  fl.style.top_margin = 8
  fl.add { type = "label", style = "caption_label", caption = { "production-plus." .. key } }
  local s
  if sub then
    s = fl.add { type = "label", caption = { "production-plus." .. sub } }
    s.style.font_color = CLR.LABEL
  end
  return fl, s
end

function PT.stat(parent, key, width, tip)
  local box = parent.add { type = "frame", style = "pp_row", direction = "vertical" }
  box.style.width = width
  box.style.padding = { 4, 12, 6, 12 }
  local k = box.add { type = "label", caption = { "production-plus." .. key }, tooltip = tip and { "production-plus." .. tip } or nil }
  k.style.font_color = { 0.75, 0.75, 0.75 }
  local v = box.add { type = "label", style = "caption_label", caption = "…" }
  return v
end

function PT.header(parent, st, tbl)
  local cols = PT.COLS[tbl]
  local widths = PT.widths(cols)
  local srt = PT.sort_state(st, tbl)
  local h = parent.add { type = "flow", direction = "horizontal" }
  h.style.horizontal_spacing = TG.COL_GAP
  h.style.padding = { 4, 0, 2, TG.ROW_LEFT_PAD }
  for i, c in ipairs(cols) do
    if c.nosort then
      local e = h.add { type = "empty-widget" }
      e.style.width = widths[i]
    else
      local active = srt.col == c.col
      local arrow = active and (srt.asc and " [img=pp-sort-asc]" or " [img=pp-sort-desc]") or ""
      local tip = c.tip and { "", { "production-plus." .. c.tip }, "\n", { "production-plus.sort-tooltip" } } or { "production-plus.sort-tooltip" }
      local l = h.add { type = "label", style = "caption_label", caption = { "", { "production-plus." .. c.key }, arrow },
        tooltip = tip, tags = { pp = "pt_sort", tbl = tbl, col = c.col } }
      l.style.width = widths[i]
      if c.col ~= "name" then l.style.horizontal_align = "right" end
      if not active then l.style.font_color = { 0.85, 0.85, 0.85 } end
    end
  end
end

function PT.new_row(t, tbl)
  local cols = PT.COLS[tbl]
  local widths = PT.widths(cols)
  local box = t.add { type = "frame", style = "pp_row" }
  box.style.horizontally_stretchable = true
  local row = box.add { type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = TG.COL_GAP
  row.style.left_padding = TG.ROW_LEFT_PAD
  row.style.right_padding = TG.ROW_RIGHT_PAD
  row.style.height = PT.ROW_H
  local sh = { el = box, l = {}, c = {} }
  for i, c in ipairs(cols) do
    if c.col == "name" then
      local cell = row.add { type = "flow", direction = "horizontal" }
      cell.style.vertical_align = "center"
      cell.style.horizontal_spacing = 8
      cell.style.width = widths[i]
      sh.icon = cell.add { type = "sprite", sprite = "utility/questionmark", resize_to_sprite = false }
      sh.icon.style.width = 28
      sh.icon.style.height = 28
      sh.icon.style.stretch_image_to_widget_size = true
      sh.name = cell.add { type = "label" }
    elseif c.col == "share" then
      local cell = row.add { type = "flow", direction = "horizontal" }
      cell.style.vertical_align = "center"
      cell.style.horizontal_spacing = 8
      cell.style.width = widths[i]
      sh.bar = cell.add { type = "progressbar", value = 0 }
      sh.bar.style.width = widths[i] - PT.SHARE_LBL - 8
      local l = cell.add { type = "label" }
      l.style.width = PT.SHARE_LBL
      l.style.horizontal_align = "right"
      sh.l.share = l
    elseif c.col == "find" then
      local fl = row.add { type = "flow", direction = "horizontal" }
      fl.style.width = widths[i]
      fl.style.horizontal_align = "right"
      sh.find = fl.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/search_icon", "utility/questionmark"),
        tooltip = { "production-plus.pt-find-tooltip" } }
    else
      local l = row.add { type = "label" }
      l.style.width = widths[i]
      l.style.horizontal_align = "right"
      sh.l[c.col] = l
    end
  end
  return sh
end

-- d = { k, sprite, name, vals = { col = text }, colors = { col = color }, bar, bar_color, find }
function PT.fill(sh, d)
  if sh.k ~= d.k then
    sh.k = d.k
    sh.icon.sprite = d.sprite
    sh.name.caption = d.name
    if sh.find then
      sh.find.visible = d.find ~= nil
      sh.find.tags = { pp = "pt_find", name = d.find or "" }
    end
    sh.c = {}
  end
  for col, l in pairs(sh.l) do
    local text = d.vals[col] or ""
    if sh.c[col] ~= text then sh.c[col] = text; l.caption = text end
    local color = (d.colors and d.colors[col]) or CLR.WHITE
    local ck = "f" .. col
    if sh.c[ck] ~= color then sh.c[ck] = color; l.style.font_color = color end
  end
  if sh.bar then
    local v = math.max(0, math.min(1, d.bar or 0))
    if sh.c.bar ~= v then sh.c.bar = v; sh.bar.value = v end
    if sh.c.bc ~= d.bar_color then sh.c.bc = d.bar_color; sh.bar.style.color = d.bar_color end
  end
  if sh.find and sh.c.fv ~= (d.find ~= nil) then
    sh.c.fv = d.find ~= nil
    sh.find.visible = d.find ~= nil
    sh.find.tags = { pp = "pt_find", name = d.find or "" }
  end
end

function PT.render(t, rows, list, tbl)
  for i, d in ipairs(list) do
    local sh = rows[i]
    if not sh then sh = PT.new_row(t, tbl); rows[i] = sh end
    PT.fill(sh, d)
  end
  for i = #rows, #list + 1, -1 do
    if rows[i].el.valid then rows[i].el.destroy() end
    rows[i] = nil
  end
end

function PT.build(parent, player, st)
  local surface = resolve_surface(player, st) or player.surface
  local f = parent.add { type = "frame", name = "pp_panel_table", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  if true then return GB.so_build(f, player, st, surface) end   -- 0.4.0: one page on every planet with a pollutant
  local h = f.add { type = "flow", direction = "horizontal" }
  h.style.padding = { 4, 8, 4, 12 }
  h.style.height = 36
  h.style.vertical_align = "center"
  h.style.horizontal_spacing = 16
  h.add { type = "label", style = "caption_label", caption = { "production-plus.ph-title" } }
  local assess = h.add { type = "label", caption = "…", tooltip = { "production-plus.ph-assess-tooltip" } }
  PL.strips_build(f, player, st, surface)
  st.ph_view.assess = assess

  local sp = f.add { type = "scroll-pane", style = "pp_table_scroll", vertical_scroll_policy = "auto-and-reserve-space", horizontal_scroll_policy = "never" }
  sp.style.height = TG.TABLE_H - 36 - 2 * PL.STRIP.H - PL.STRIP.LAST_H - 4
  sp.style.width = TG.TABLE_W
  local body = sp.add { type = "flow", direction = "vertical" }
  body.style.vertical_spacing = 6
  body.style.horizontally_stretchable = true
  local v = { surface = surface.name }

  -- totals
  local top = body.add { type = "flow", direction = "horizontal" }
  top.style.horizontal_spacing = TG.COL_GAP
  local SW = math.floor((TG.ROW_INNER_W - 3 * TG.COL_GAP) / 4)
  v.sum = {
    e = PT.stat(top, "emitted", SW), a = PT.stat(top, "absorbed", SW),
    n = PT.stat(top, "net", SW), s = PT.stat(top, "pollution-on-surface", SW),
  }

  -- enemy contact
  local _, esub = PT.caption(body, "pt-enemy", "pt-enemy-sub")
  v.status = esub
  local en = body.add { type = "flow", direction = "horizontal" }
  en.style.horizontal_spacing = TG.COL_GAP
  en.style.vertical_align = "center"
  local EW = math.floor((TG.ROW_INNER_W - 160 - 3 * TG.COL_GAP) / 3)
  v.enemy = {
    inside = PT.stat(en, "pt-inside", EW, "pt-inside-tooltip"),
    absorbed = PT.stat(en, "pt-spawner-absorbed", EW, "pt-spawner-absorbed-tooltip"),
    near = PT.stat(en, "pt-nearest", EW, "pt-nearest-tooltip"),
  }
  local btn = en.add { type = "button", caption = { "production-plus.pt-show-spawners" }, tags = { pp = "pt_spawners" },
    tooltip = { "production-plus.pt-show-spawners-tooltip" } }
  btn.style.width = 160
  v.enemy.btn = btn

  -- sources
  PT.caption(body, "pt-sources")
  PT.header(body, st, "src")
  v.src = body.add { type = "table", column_count = 1 }
  v.src.style.vertical_spacing = 4
  v.src.style.horizontally_stretchable = true
  v.src_rows = {}

  -- products
  PT.caption(body, "pt-products", "pt-products-sub")
  PT.header(body, st, "prod")
  v.prod = body.add { type = "table", column_count = 1 }
  v.prod.style.vertical_spacing = 4
  v.prod.style.horizontally_stretchable = true
  v.prod_rows = {}
  v.prod_empty = body.add { type = "label", caption = "" }
  v.prod_empty.style.font_color = CLR.LABEL
  v.prod_empty.style.left_padding = 8

  st.pt_view = v
end

function PT.lname(kind, name)
  local proto = KIND.proto(kind, name)
  return proto and proto.localised_name or name
end

function PT.matches(player, st, kind, name)
  local q = st.search
  if not q or q == "" then return true end
  if string.find(name, q, 1, true) then return true end
  local t = translated(player.index, kind, name)
  return t ~= nil and string.find(t, q, 1, true) ~= nil
end

function PT.sort(list, srt, val)
  table.sort(list, function(a, b)
    local x, y = val(a, srt.col), val(b, srt.col)
    if x == y then return a.name < b.name end
    if srt.asc then return x < y end
    return x > y
  end)
end

function PT.made(kind, name, istats, fstats, scale)
  local total = 0
  pcall(function()
    if kind == "items" then
      for q, qp in pairs(prototypes.quality) do
        if not qp.hidden then total = total + read_count(istats, { name = name, quality = q }, "input", scale) end
      end
    else
      total = read_count(fstats, name, "input", scale)
    end
  end)
  return total
end

function PT.refresh(player, st)
  local v = st.pt_view
  if v and v.spore then return GB.so_refresh(player, st) end
  if not (v and v.src and v.src.valid) then return end
  local surface = resolve_surface(player, st) or player.surface
  local force = player.force
  local data = PS.get(force, surface)
  local idx = player.index

  local E, A, spawn_abs = 0, 0, 0
  local emit, absb = {}, {}
  for _, r in ipairs(st.raw_list or {}) do
    E, A = E + r.p, A + r.c
    local proto = prototypes.entity[r.name]
    if r.c > EPS and proto and proto.type == "unit-spawner" then spawn_abs = spawn_abs + r.c end
    if PT.matches(player, st, "pollution", r.name) then
      if r.p > EPS then emit[#emit + 1] = r end
      if r.c > EPS then absb[#absb + 1] = r end
    end
  end

  -- totals
  local net = E - A
  local ok, total = pcall(function() return surface.get_total_pollution() end)
  v.sum.e.caption = fmt_amount(E)
  v.sum.a.caption = fmt_amount(A)
  v.sum.n.caption = fmt_net(net)
  v.sum.n.style.font_color = math.abs(net) < 0.05 and CLR.WHITE or net > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN
  v.sum.s.caption = ok and short(total or 0) or "?"

  -- enemy contact
  local scanning = PS.scanning(force, surface)
  v.status.caption = scanning and { "production-plus.pt-enemy-sub-scanning" } or { "production-plus.pt-enemy-sub" }
  local ec = v.enemy
  if not data then
    ec.inside.caption, ec.near.caption = "…", "…"
    ec.btn.enabled = false
  elseif data.total == 0 then
    ec.inside.caption = "0"
    ec.inside.style.font_color = CLR.WHITE
    ec.near.caption = { "production-plus.pt-no-spawners" }
    ec.btn.enabled = false
  else
    local n = #data.in_cloud
    ec.inside.caption = { "production-plus.pt-inside-n", n, data.total }
    ec.inside.style.font_color = n > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN
    if data.near then
      ec.near.caption = { "production-plus.pt-near", data.near.r, PT.compass(data.near.dx, data.near.dy) }
      ec.near.style.font_color = data.near.r <= 2 and CLR.COLOR_RED or CLR.WHITE
    else
      ec.near.caption = { "production-plus.pt-near-none", PS.NEAR }
      ec.near.style.font_color = CLR.WHITE
    end
    ec.btn.enabled = n > 0
  end
  ec.absorbed.caption = fmt_amount(spawn_abs)
  ec.absorbed.style.font_color = spawn_abs > 0.05 and CLR.COLOR_RED or CLR.WHITE
  PL.strips_refresh(player, st, surface, E, A, spawn_abs, data)

  -- sources: emitters (sortable), then what absorbs it
  local srt = PT.sort_state(st, "src")
  local names = {}
  local function sname(r)
    local t = names[r.name]
    if not t then t = translated(idx, "pollution", r.name) or r.name; names[r.name] = t end
    return t
  end
  PT.sort(emit, srt, function(r, col)
    local s = data and data.src[r.name]
    if col == "name" then return sname(r) end
    if col == "n" then return s and s.n or -1 end
    if col == "per" then return (s and s.n > 0) and r.p / s.n or -1 end
    return r.p
  end)
  table.sort(absb, function(a, b) if a.c ~= b.c then return a.c > b.c end return a.name < b.name end)
  local RED, GREEN = { r = 0.85, g = 0.3, b = 0.25 }, { r = 0.3, g = 0.75, b = 0.3 }
  local list = {}
  for _, r in ipairs(emit) do
    local s = data and data.src[r.name]
    local count, per = "…", "…"
    if data then
      count = s and PT.int(s.n) or "—"
      per = (s and s.n > 0) and fmt_amount(r.p / s.n) or "—"
    end
    list[#list + 1] = {
      k = "e|" .. r.name, sprite = KIND.sprite("pollution", r.name), name = PT.lname("pollution", r.name),
      vals = { n = count, emit = fmt_amount(r.p), share = fmt_share(r.p, E), per = per },
      colors = { emit = CLR.COLOR_RED },
      bar = E > EPS and r.p / E or 0, bar_color = RED,
      find = (s and s.n > 0) and r.name or nil,
    }
  end
  for _, r in ipairs(absb) do
    list[#list + 1] = {
      k = "a|" .. r.name, sprite = KIND.sprite("pollution", r.name), name = PT.lname("pollution", r.name),
      vals = { n = "—", emit = fmt_net(-r.c), share = fmt_share(r.c, A), per = "—" },
      colors = { emit = CLR.COLOR_GREEN },
      bar = A > EPS and r.c / A or 0, bar_color = GREEN,
    }
  end
  PT.render(v.src, v.src_rows, list, "src")

  -- products: each building's measured share of its type's pollution, credited to what it makes
  local prods = {}
  if data then
    local scale = SCALE_BY_KEY[st.scale]
    local minutes = scale_minutes(scale)
    local istats = force.get_item_production_statistics(surface)
    local fstats = force.get_fluid_production_statistics(surface)
    for pk, users in pairs(data.prod) do
      local kind, name = pk:match("^(%a+)|(.*)$")
      if kind and KIND.proto(kind, name) and PT.matches(player, st, kind, name) then
        local pol = 0
        for n, pn in pairs(users) do
          local s = data.src[n]
          local row = st.raw_map and st.raw_map[n .. "|*"]
          if s and row and row.p > EPS then
            local W = s.wr > 0 and s.wr or s.wa
            local w = s.wr > 0 and pn.wr or pn.wa
            if W > 0 then pol = pol + row.p * w / W end
          end
        end
        if pol > EPS then
          prods[#prods + 1] = { kind = kind, name = name, pol = pol, made = PT.made(kind, name, istats, fstats, scale) / minutes }
        end
      end
    end
  end
  local psrt = PT.sort_state(st, "prod")
  local pnames = {}
  PT.sort(prods, psrt, function(p, col)
    if col == "name" then
      local t = pnames[p.name]
      if not t then t = translated(idx, p.kind, p.name) or p.name; pnames[p.name] = t end
      return t
    end
    if col == "made" then return p.made end
    if col == "per" then return p.made > EPS and p.pol / p.made or -1 end
    return p.pol
  end)
  local plist = {}
  for _, p in ipairs(prods) do
    plist[#plist + 1] = {
      k = p.kind .. "|" .. p.name, sprite = KIND.sprite(p.kind, p.name), name = PT.lname(p.kind, p.name),
      vals = { made = fmt_amount(p.made), pol = fmt_amount(p.pol), share = fmt_share(p.pol, E),
        per = p.made > EPS and commas(p.pol / p.made * 1000) or "—" },
      colors = { pol = CLR.COLOR_RED },
      bar = E > EPS and p.pol / E or 0, bar_color = RED,
    }
  end
  PT.render(v.prod, v.prod_rows, plist, "prod")
  v.prod_empty.caption = (not data) and { "production-plus.pt-scanning" } or (#plist == 0 and { "production-plus.pt-products-none" } or "")
  v.prod_empty.visible = (not data) or #plist == 0
end

---------------------------------------------------------------------------
-- Evolution tab (Table view only). The game keeps no evolution history, so the
-- mod records one value per graph sample for each surface with enemies.
---------------------------------------------------------------------------

EV.EVERY = 120   -- ticks; the finest scale shown is 10m (one sample per 120 ticks)
EV.SCALES = { "ten_minutes", "one_hour", "ten_hours", "fifty_hours", "two_hundred_fifty_hours", "one_thousand_hours" }
EV.KEEP = SAMPLES + SMOOTH + GROUP + 4

function EV.read(surface, what)
  local enemy = game.forces.enemy
  if not (enemy and surface and surface.valid) then return nil end
  local ok, v = pcall(function()
    if what == "time" then return enemy.get_evolution_factor_by_time(surface)
    elseif what == "pollution" then return enemy.get_evolution_factor_by_pollution(surface)
    elseif what == "kills" then return enemy.get_evolution_factor_by_killing_spawners(surface)
    end
    return enemy.get_evolution_factor(surface)
  end)
  return ok and type(v) == "number" and v or nil
end

function EV.record(tick)
  storage.evo = storage.evo or {}
  for _, s in pairs(game.surfaces) do
    if s.valid and s.name ~= GRAPH_SURFACE and not s.platform then
      local rec = storage.evo[s.name]
      local v = EV.read(s)
      if v and (v > 0 or rec) then
        if not rec then rec = {}; storage.evo[s.name] = rec end
        for _, key in ipairs(EV.SCALES) do
          local t = TICKS_PER_SAMPLE[key]
          if tick % t == 0 then
            local ring = rec[key]
            if not ring then ring = {}; rec[key] = ring end
            local n = tick / t
            ring[n] = v * 100
            ring[n - EV.KEEP] = nil
          end
        end
      end
    end
  end
end

EV.ROWS = { { key = "time", color = { 0.55, 0.75, 1 } }, { key = "pollution", color = { 0.9, 0.45, 0.35 } }, { key = "kills", color = { 0.9, 0.75, 0.3 } } }

-- Evolution stages, read from the spawners' own unit lists (works with modded enemies).
function EV.pev(pt) return pt.evolution_factor or pt[1] or 0 end
function EV.pw(pt) return pt.weight or pt[2] or 0 end

function EV.weight(points, e)
  local n = #points
  if n == 0 then return 0 end
  if e <= EV.pev(points[1]) then return EV.pw(points[1]) end
  for i = 2, n do
    local b = points[i]
    if e <= EV.pev(b) then
      local a = points[i - 1]
      local span = EV.pev(b) - EV.pev(a)
      local f = span > 0 and (e - EV.pev(a)) / span or 1
      return EV.pw(a) + (EV.pw(b) - EV.pw(a)) * f
    end
  end
  return EV.pw(points[n])
end

-- Evolution at which a unit starts to appear.
function EV.start(points)
  for i, pt in ipairs(points) do
    if EV.pw(pt) > 0 then return i > 1 and EV.pev(points[i - 1]) or EV.pev(pt) end
  end
  return 1
end

-- Lanes for the stage section: one for base types (spawners), one per spawner type
-- (its units), one for worms. Built from what's on the planet plus what the planet's
-- map generation places, read from the game data, cached for 10 minutes per surface.
function EV.req(proto)
  local ok, v = pcall(function() return proto.build_base_evolution_requirement end)
  return ok and type(v) == "number" and v or 0
end

function EV.lanes(surface)
  storage.evo_sp = storage.evo_sp or {}
  local c = storage.evo_sp[surface.name]
  if c and c.lanes and game.tick - c.t < 36000 then return c.lanes end
  local spawners, worms = {}, {}
  local function note(name, n)
    local p = prototypes.entity[name]
    if not p then return end
    if p.type == "unit-spawner" then spawners[name] = (spawners[name] or 0) + n
    elseif p.type == "turret" then worms[name] = (worms[name] or 0) + n end
  end
  pcall(function()
    for _, e in pairs(surface.find_entities_filtered { type = { "unit-spawner", "turret" }, force = "enemy", limit = 1000 }) do
      if e.valid then note(e.name, 1) end
    end
  end)
  pcall(function()   -- what this planet's map generation places, so upcoming types show too
    local ap = surface.map_gen_settings.autoplace_settings
    local ent = ap and ap.entity and ap.entity.settings
    for name in pairs(ent or {}) do note(name, 0) end
  end)

  local function sorted(set, start_of)
    local out = {}
    for name, n in pairs(set) do out[#out + 1] = { name = name, n = n, start = start_of(name) } end
    table.sort(out, function(a, b) if a.start ~= b.start then return a.start < b.start end return a.name < b.name end)
    return out
  end
  local lanes = {}
  local sp = sorted(spawners, function(n) return EV.req(prototypes.entity[n]) end)
  if #sp > 0 then lanes[#lanes + 1] = { kind = "bases", label = { "production-plus.lane-bases" }, entries = sp } end

  local by_count = {}
  for _, s in ipairs(sp) do by_count[#by_count + 1] = s end
  table.sort(by_count, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.name < b.name end)
  for _, s in ipairs(by_count) do
    local units = prototypes.entity[s.name].result_units
    if units and #units > 0 then
      local u = {}
      for _, ru in ipairs(units) do
        local pts = {}
        for _, pt in ipairs(ru.spawn_points or {}) do pts[#pts + 1] = { EV.pev(pt), EV.pw(pt) } end
        u[#u + 1] = { name = ru.unit, points = pts, start = EV.start(pts) }
      end
      table.sort(u, function(a, b) if a.start ~= b.start then return a.start < b.start end return a.name < b.name end)
      lanes[#lanes + 1] = { kind = "units", label = EV.name(s.name), icon = s.name, entries = u }
    end
  end
  local wm = sorted(worms, function(n) return EV.req(prototypes.entity[n]) end)
  if #wm > 0 then lanes[#lanes + 1] = { kind = "worms", label = { "production-plus.lane-worms" }, entries = wm } end

  if #lanes == 0 and c and c.lanes then lanes = c.lanes end
  storage.evo_sp[surface.name] = { t = game.tick, lanes = lanes }
  return lanes
end

function EV.name(name)
  local p = prototypes.entity[name]
  return p and p.localised_name or name
end

function EV.icon(parent, sprite, size)
  local sp = parent.add { type = "sprite", sprite = helpers.is_valid_sprite_path(sprite) and sprite or "utility/questionmark" }
  sp.style.width = size
  sp.style.height = size
  sp.style.stretch_image_to_widget_size = true
  return sp
end

---------------------------------------------------------------------------
-- Expansion, as seen by radar. Per force and surface; only what happens inside
-- chunks the force's radars currently see is recorded.
---------------------------------------------------------------------------

EV.BASE_KEEP = 200     -- base sightings kept per force and surface
EV.SAME_BASE = 300     -- ticks: buildings this close in time and space are one base

function EV.cooldown(e)
  local ok, lo, hi = pcall(function()
    local x = game.map_settings.enemy_expansion
    return x.min_expansion_cooldown, x.max_expansion_cooldown
  end)
  if not (ok and lo and hi) then return nil end
  return hi - (hi - lo) * math.max(0, math.min(1, e))
end

function EV.watchers(surface, pos)
  local out = {}
  local cp = { x = math.floor(pos.x / 32), y = math.floor(pos.y / 32) }
  for _, force in pairs(game.forces) do
    if #force.players > 0 then
      local ok, vis = pcall(function() return force.is_chunk_visible(surface, cp) end)
      if ok and vis then out[#out + 1] = force end
    end
  end
  return out
end

function EV.exp(force_name, surface_name)
  storage.exp = storage.exp or {}
  local f = storage.exp[force_name]
  if not f then f = {}; storage.exp[force_name] = f end
  local x = f[surface_name]
  if not x then x = { bases = {}, total = 0 }; f[surface_name] = x end
  return x
end

function EV.on_base(e)
  local ent = e.entity
  if not (ent and ent.valid) then return end
  local surface, pos = ent.surface, ent.position
  for _, force in ipairs(EV.watchers(surface, pos)) do
    local x = EV.exp(force.name, surface.name)
    local last = x.bases[#x.bases]
    if last and game.tick - last.tick <= EV.SAME_BASE and (last.x - pos.x) ^ 2 + (last.y - pos.y) ^ 2 < 64 * 64 then
      last.n = last.n + 1
    else
      x.bases[#x.bases + 1] = { tick = game.tick, x = pos.x, y = pos.y, n = 1 }
      x.total = x.total + 1
      if #x.bases > EV.BASE_KEEP then table.remove(x.bases, 1) end
      x.seen = game.tick
      x.cooldown = EV.cooldown(EV.read(surface) or 0)
    end
  end
end

function EV.on_party(e)
  local g = e.group or e.unit
  if not (g and g.valid) then return end
  local ok, surface, pos, size = pcall(function()
    local members = g.members
    return g.surface, g.position, members and #members or 1
  end)
  if not (ok and surface and pos) then return end
  for _, force in ipairs(EV.watchers(surface, pos)) do
    local x = EV.exp(force.name, surface.name)
    x.party, x.party_tick = size, game.tick
  end
end

script.on_event(defines.events.on_biter_base_built, EV.on_base)
script.on_event(defines.events.on_build_base_arrived, EV.on_party)

function EV.show_base(player, st)
  local view = st.evo_view
  if not view then return end
  local x = storage.exp and storage.exp[player.force.name] and storage.exp[player.force.name][view.surface]
  if not (x and #x.bases > 0) then return end
  view.map_i = ((view.map_i or 0) % math.min(#x.bases, 10)) + 1
  local b = x.bases[#x.bases - view.map_i + 1]
  local surface = game.surfaces[view.surface]
  if not (b and surface) then return end
  pcall(function() player.set_controller { type = defines.controllers.remote, position = { b.x, b.y }, surface = surface } end)
  GB.ZL.zoom(player, 0.5)
  for _, mode in ipairs({ "game", "chart" }) do
    pcall(function()
      rendering.draw_rectangle { color = { 1, 0.4, 0.3 }, width = 4, filled = false,
        left_top = { b.x - 12, b.y - 12 }, right_bottom = { b.x + 12, b.y + 12 },
        surface = surface, players = { player }, time_to_live = 600, render_mode = mode }
    end)
  end
end

---------------------------------------------------------------------------
-- Enemy tab layout
---------------------------------------------------------------------------

-- Stage section under the two columns: one lane per enemy type on a shared 0-100% scale.
EV.LABEL_W, EV.MIX_W = 150, 300

function EV.build_stages(f, st, surface, view)
  local lanes = EV.lanes(surface)
  if #lanes == 0 then return end
  local sec = f.add { type = "flow", direction = "vertical" }
  sec.style.padding = { 8, 24, 4, 24 }
  sec.style.vertical_spacing = 4
  sec.add { type = "label", style = "caption_label", caption = { "production-plus.evolution-stage" } }
  local BW = TG.TABLE_W - 48 - 16 - EV.LABEL_W - EV.MIX_W - 24
  local sp = sec.add { type = "scroll-pane", style = "pp_table_scroll", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = TG.TABLE_H - 36 - GRAPH_H - 200 - 40
  sp.style.width = TG.TABLE_W - 48
  view.lanes, view.bw = {}, BW
  local lines = {}   -- graph: one dashed line per distinct start above 0

  for li, lane in ipairs(lanes) do
    -- group entries that start together
    local stages = {}
    for _, en in ipairs(lane.entries) do
      local last = stages[#stages]
      if last and en.start <= last.start + 1e-6 then
        last.names[#last.names + 1] = en.name
      else
        stages[#stages + 1] = { start = en.start, names = { en.name } }
      end
    end
    for _, sg in ipairs(stages) do
      if sg.start > 0 then
        local k = string.format("%.3f", sg.start)
        lines[k] = lines[k] or { v = sg.start * 100, names = {} }
        for _, n in ipairs(sg.names) do table.insert(lines[k].names, n) end
      end
    end

    local box = sp.add { type = "flow", direction = "vertical" }
    box.style.vertical_spacing = 2
    box.style.bottom_margin = 6
    local top = box.add { type = "flow", direction = "horizontal" }
    top.style.vertical_align = "center"
    top.style.horizontal_spacing = 8
    local lab = top.add { type = "flow", direction = "horizontal" }
    lab.style.width = EV.LABEL_W
    lab.style.vertical_align = "center"
    lab.style.horizontal_spacing = 4
    if lane.icon then EV.icon(lab, "entity/" .. lane.icon, 20) end
    local ln = lab.add { type = "label", caption = lane.label }
    ln.style.font_color = { 0.85, 0.85, 0.85 }
    local rowA = top.add { type = "flow", direction = "horizontal" }
    rowA.style.width = BW
    rowA.style.horizontal_spacing = 0
    local mix = top.add { type = "flow", direction = "horizontal" }
    mix.style.width = EV.MIX_W
    mix.style.vertical_align = "center"
    mix.style.horizontal_spacing = 4
    local function indented(parent)
      local r = parent.add { type = "flow", direction = "horizontal" }
      r.style.horizontal_spacing = 0
      r.add { type = "empty-widget" }.style.width = EV.LABEL_W + 8
      return r
    end
    local segrow = indented(box)
    local rowB = indented(box)
    local nrow = box.add { type = "flow", direction = "horizontal" }
    nrow.add { type = "empty-widget" }.style.width = EV.LABEL_W + 4
    local nxt = nrow.add { type = "label", caption = "" }
    nxt.style.font_color = CLR.LABEL

    -- Labels alternate above (odd stages) and below (even stages) the bar, so each one
    -- has room up to the stage after next. The last label in a row may grow leftwards.
    local n = #stages
    local x = {}
    for i, sg in ipairs(stages) do x[i] = math.floor(sg.start * BW + 0.5) end
    x[n + 1] = BW
    local function need(sg)
      local nm = sg.names[1]
      return #sg.names * 22 + 8 + (#nm + 10 + (#sg.names > 1 and 3 or 0)) * 7
    end
    local cells = { {}, {} }
    for i = 1, n do
      local r = (i % 2 == 1) and 1 or 2
      cells[r][#cells[r] + 1] = { i = i, a = x[i], b = x[math.min(i + 2, n + 1)] }
    end
    for r = 1, 2 do
      local list = cells[r]
      local c = list[#list]
      if c and need(stages[c.i]) > c.b - c.a and c.i > 1 then
        -- right-align the last label and let it start where the previous one in this row ends
        local p = list[#list - 1]
        local start = math.max(p and (p.a + need(stages[p.i])) or 0, BW - need(stages[c.i]))
        c.a = math.min(c.a, start)
        if p then p.b = math.max(p.a + 24, math.min(p.b, c.a)) end
        c.a = math.max(c.a, p and p.b or 0)
        c.right = true
      end
    end
    local segs = {}
    for i, sg in ipairs(stages) do
      local stop = stages[i + 1] and stages[i + 1].start or 1
      local w = math.max(8, x[i + 1] - x[i])
      local pb = segrow.add { type = "progressbar", value = 0 }
      pb.style.width = w
      pb.style.color = CLR.STAGES[(i - 1) % #CLR.STAGES + 1]
      segs[i] = { bar = pb, start = sg.start, stop = stop }
    end
    for r, row in ipairs({ rowA, rowB }) do
      local cursor = 0
      for _, c in ipairs(cells[r]) do
        local sg = stages[c.i]
        if c.a > cursor then row.add { type = "empty-widget" }.style.width = c.a - cursor end
        local pct = string.format("%d", math.floor(sg.start * 100 + 0.5))
        local tip = { "" }
        for k, nm in ipairs(sg.names) do
          tip[#tip + 1] = { "production-plus.evolution-unit-tooltip", EV.name(nm), pct }
          if k < #sg.names then tip[#tip + 1] = "\n" end
        end
        segs[c.i].bar.tooltip = tip
        local w = math.max(8, c.b - c.a)
        local cell = row.add { type = "flow", direction = "horizontal" }
        cell.style.width = w
        cell.style.vertical_align = "center"
        cell.style.horizontal_spacing = 2
        if c.right then cell.style.horizontal_align = "right" end
        local fits = need(sg) <= w
        for k, nm in ipairs(sg.names) do
          if fits or k == 1 then EV.icon(cell, "entity/" .. nm, 20).tooltip = tip end
        end
        if fits then
          local l = cell.add { type = "label", caption = { "", EV.name(sg.names[1]), #sg.names > 1 and " +" .. (#sg.names - 1) or "", " · ", pct, "%" }, tooltip = tip }
          l.style.font_color = { 0.8, 0.8, 0.8 }
          l.style.left_margin = 2
        end
        cursor = c.a + w
      end
    end
    view.lanes[li] = { lane = lane, stages = stages, segs = segs, mix = mix, next = nxt, mixkey = nil }
  end

  local mrow = sp.add { type = "flow", direction = "horizontal" }
  mrow.style.horizontal_spacing = 0
  view.mpad = mrow.add { type = "empty-widget" }
  view.mpad.style.width = 0
  view.mlabel = mrow.add { type = "label", style = "caption_label", caption = "" }

  local g = st.graphs[4]
  if g then
    g.stages = {}
    for _, l in pairs(lines) do
      local label = { "", string.format("%d%%: ", math.floor(l.v + 0.5)), EV.name(l.names[1]), #l.names > 1 and (" +" .. (#l.names - 1)) or "" }
      g.stages[#g.stages + 1] = { v = l.v, label = label }
    end
    table.sort(g.stages, function(a, b) return a.v < b.v end)
  end
end

function EV.refresh_stages(view, e)
  if not view.lanes then return end
  for _, L in ipairs(view.lanes) do
    for _, sg in ipairs(L.segs) do
      local span = sg.stop - sg.start
      sg.bar.value = math.max(0, math.min(1, span > 0 and (e - sg.start) / span or 0))
    end
    -- what this lane makes right now
    local items, key = {}, {}
    if L.lane.kind == "units" then
      local total = 0
      for _, u in ipairs(L.lane.entries) do u.w = math.max(0, EV.weight(u.points, e)); total = total + u.w end
      for _, u in ipairs(L.lane.entries) do
        if u.w > 0 and total > 0 then
          local p = math.floor(u.w / total * 100 + 0.5)
          items[#items + 1] = { u.name, p .. "%" }
          key[#key + 1] = u.name .. p
        end
      end
    else
      for _, en in ipairs(L.lane.entries) do
        if en.start <= e + 1e-9 then items[#items + 1] = { en.name }; key[#key + 1] = en.name end
      end
    end
    local k = table.concat(key, ",")
    if L.mixkey ~= k then
      L.mixkey = k
      L.mix.clear()
      for _, it in ipairs(items) do
        EV.icon(L.mix, "entity/" .. it[1], 20).tooltip = EV.name(it[1])
        if it[2] then L.mix.add { type = "label", caption = it[2] }.style.right_margin = 6 end
      end
    end
    local nxt
    for _, sg in ipairs(L.stages) do
      if sg.start > e + 1e-9 then nxt = sg break end
    end
    if nxt then
      L.next.caption = { "production-plus.evolution-next", EV.name(nxt.names[1]),
        string.format("%.0f", nxt.start * 100), string.format("%.1f", (nxt.start - e) * 100) }
    else
      L.next.caption = { "production-plus.lane-done-" .. L.lane.kind }
    end
  end
  local x = math.floor(math.max(0, math.min(1, e)) * view.bw + 0.5)
  view.mpad.style.width = EV.LABEL_W + 8 + math.max(0, x - 6)
  view.mlabel.caption = string.format("[img=pp-sort-asc] %.1f%%", e * 100)
end

---------------------------------------------------------------------------
-- Enemy tab on planets with demolisher territories (Vulcanus and modded ones).
-- Lists guarded territories touching the force's safe area (spawn zone plus cleared
-- territories), with a map of the selected one: outline, patrol route and the
-- demolisher, exact while radar sees it, otherwise a predicted circle.
---------------------------------------------------------------------------

EV.V = {
  BAND = 1,
  Z_MIN = 0.02, Z_MAX = 8,   -- tab map zoom limits
  MAP_H = 260,
  SEEN_EVERY = 300,        -- background sighting check (ticks)
  SEL_EVERY = 10,          -- selected territory check while the tab is open
  GIVE_UP = 18000,         -- 5 min: circle reaches R_MAX and the estimate becomes "somewhere on its route"
  R_MIN = 48,              -- predicted circle radius right after radar loses sight (tiles)
  R_MAX = 128,             -- radius at GIVE_UP
  FALLBACK_SPEED = 0.05,   -- tiles per tick if the unit's speed is unknown
  MAX_FILL = 20000,        -- chunk cap for the safe-area fill
}

function EV.has_territories(surface)
  local ok, t = pcall(function() return surface.get_territories() end)
  return ok and t and #t > 0
end

function EV.ckey(x, y) return x .. "," .. y end

function EV.unit_head(u)
  local ok, nodes = pcall(function() return u.get_body_nodes() end)
  if ok and nodes and nodes[1] then return nodes[1] end
  return nil
end

-- Territory facts for one force: frontier territories, cached until a demolisher dies or 60 s pass.
function EV.frontier(player, surface)
  storage.vul = storage.vul or {}
  local key = player.force.name .. "|" .. surface.name
  local c = storage.vul[key]
  if c and not c.dirty and game.tick - c.t < 3600 then return c end

  local terrs = surface.get_territories()
  local owner, info = {}, {}
  for i, t in ipairs(terrs) do
    local units = {}
    for _, u in ipairs(t.get_segmented_units()) do if u.valid then units[#units + 1] = u end end
    local chunks = t.get_chunks()
    local sx, sy, n = 0, 0, 0
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, ch in ipairs(chunks) do
      owner[EV.ckey(ch.x, ch.y)] = i
      sx, sy, n = sx + ch.x, sy + ch.y, n + 1
      if ch.x < x0 then x0 = ch.x end
      if ch.y < y0 then y0 = ch.y end
      if ch.x > x1 then x1 = ch.x end
      if ch.y > y1 then y1 = ch.y end
    end
    info[i] = { t = t, units = units, guarded = #units > 0, chunks = chunks,
      cx = n > 0 and (sx / n + 0.5) * 32 or 0, cy = n > 0 and (sy / n + 0.5) * 32 or 0,
      box = { x0 * 32, y0 * 32, (x1 + 1) * 32, (y1 + 1) * 32 } }
  end

  -- flood fill the safe area from spawn through generated chunks that are unguarded
  local ok, spawn = pcall(function() return player.force.get_spawn_position(surface) end)
  spawn = ok and spawn or { x = 0, y = 0 }
  local sx, sy = math.floor(spawn.x / 32), math.floor(spawn.y / 32)
  local safe, queue, head = {}, { { sx, sy } }, 1
  safe[EV.ckey(sx, sy)] = true
  local base = {}   -- safe chunks holding the force's buildings
  while head <= #queue and #queue < EV.V.MAX_FILL do
    local p = queue[head]; head = head + 1
    local x, y = p[1], p[2]
    local okb, nb = pcall(function()
      return surface.count_entities_filtered { area = { { x * 32, y * 32 }, { x * 32 + 32, y * 32 + 32 } }, force = player.force, limit = 1 }
    end)
    if okb and nb and nb > 0 then base[#base + 1] = p end
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local nx, ny = x + d[1], y + d[2]
      local k = EV.ckey(nx, ny)
      if not safe[k] and surface.is_chunk_generated { nx, ny } then
        local o = owner[k]
        if not o or not info[o].guarded then
          safe[k] = true
          queue[#queue + 1] = { nx, ny }
        end
      end
    end
  end

  local list = {}
  for i, ti in ipairs(info) do
    if ti.guarded then
      -- edge chunks: the ones touching the safe area (also where the nearest building is measured to)
      local edge, best = {}, math.huge
      for _, ch in ipairs(ti.chunks) do
        for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
          if safe[EV.ckey(ch.x + d[1], ch.y + d[2])] then edge[#edge + 1] = ch break end
        end
      end
      local touches = #edge > 0
      for _, ch in ipairs(edge) do
        for _, b in ipairs(base) do
          local dx, dy = math.abs(ch.x - b[1]), math.abs(ch.y - b[2])
          local dd = math.max(0, math.max(dx, dy) - 1) * 32
          if dd < best then best = dd end
        end
      end
      if touches then
        ti.dist = best < math.huge and best or nil
        ti.idx = i
        list[#list + 1] = ti
      end
    end
  end
  local guarded, total = 0, #info
  for _, ti in ipairs(info) do if ti.guarded then guarded = guarded + 1 end end
  c = { t = game.tick, list = list, total = total, guarded = guarded, cleared = total - guarded,
    safe_box = { (sx - 8) * 32, (sy - 8) * 32, (sx + 9) * 32, (sy + 9) * 32 } }
  storage.vul[key] = c
  return c
end

-- Sightings: per force, per demolisher (unit_number).
function EV.sight(force, u)
  local h = EV.unit_head(u)
  if not h then return false end
  local ok, vis = pcall(function() return force.is_chunk_visible(u.surface, { math.floor(h.x / 32), math.floor(h.y / 32) }) end)
  if not (ok and vis) then return false end
  storage.vul_seen = storage.vul_seen or {}
  local fs = storage.vul_seen[force.name]
  if not fs then fs = {}; storage.vul_seen[force.name] = fs end
  local path = u.territory and u.territory.get_patrol_path() or {}
  local bi, bd = 1, math.huge
  for i, p in ipairs(path) do
    local dx, dy = (p.x or p[1]) - h.x, (p.y or p[2]) - h.y
    local d = dx * dx + dy * dy
    if d < bd then bi, bd = i, d end
  end
  local prev = fs[u.unit_number]
  local dir = prev and prev.dir or 1
  if prev and prev.pi and prev.pi ~= bi and #path > 1 then
    local fwd = (bi - prev.pi) % #path
    dir = fwd <= #path / 2 and 1 or -1
  end
  local spd = math.abs(u.speed or 0)
  if spd <= 0 then spd = prev and prev.spd or EV.V.FALLBACK_SPEED end
  fs[u.unit_number] = { tick = game.tick, x = h.x, y = h.y, pi = bi, dir = dir, spd = spd }
  return true
end

function EV.vul_background(tick)
  if tick % EV.V.SEEN_EVERY ~= 0 then return end
  for _, s in pairs(game.surfaces) do
    if s.valid and not s.platform and EV.has_territories(s) then
      local ok, units = pcall(function() return s.get_segmented_units() end)
      if ok and units then
        for _, force in pairs(game.forces) do
          if #force.players > 0 then
            for _, u in ipairs(units) do if u.valid then EV.sight(force, u) end end
          end
        end
      end
    end
  end
end

-- Where a demolisher is (or probably is) for this force.
function EV.locate(force, u)
  local seen = storage.vul_seen and storage.vul_seen[force.name] and storage.vul_seen[force.name][u.unit_number]
  if not seen then return { state = "none" } end
  local age = game.tick - seen.tick
  if age <= EV.V.SEEN_EVERY + 1 then
    local h = EV.unit_head(u)
    local ok, vis = pcall(function() return h and force.is_chunk_visible(u.surface, { math.floor(h.x / 32), math.floor(h.y / 32) }) end)
    if ok and vis then return { state = "seen", x = h.x, y = h.y, age = age } end
  end
  if age >= EV.V.GIVE_UP then return { state = "lost", age = age } end
  local path = u.territory and u.territory.get_patrol_path() or {}
  local x, y = seen.x, seen.y
  if #path > 1 then
    local left = seen.spd * age
    local i = seen.pi
    while left > 0 do
      local j = (i - 1 + seen.dir) % #path + 1
      local a, b = path[i], path[j]
      local ax, ay, bx, by = a.x or a[1], a.y or a[2], b.x or b[1], b.y or b[2]
      local seg = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
      if seg >= left then
        local f = seg > 0 and left / seg or 0
        x, y = ax + (bx - ax) * f, ay + (by - ay) * f
        left = 0
      else
        left = left - seg
        x, y = bx, by
        i = j
      end
    end
  end
  return { state = "est", x = x, y = y, age = age, r = EV.V.R_MIN + (EV.V.R_MAX - EV.V.R_MIN) * math.min(1, age / EV.V.GIVE_UP) }
end

-- Map overlays for the selected territory (chart mode, this player only).
function EV.vul_clear(st)
  for _, o in ipairs(st.vul_draw or {}) do if o.valid then o.destroy() end end
  st.vul_draw = nil
  if st.vul_mark then for _, o in ipairs(st.vul_mark) do if o.valid then o.destroy() end end end
  st.vul_mark = nil
end

-- Solid yellow border of one territory (chart mode, this player only).
-- Yellow band over the territory's edge, in tiles so it scales with zoom like the game's border.
function EV.border(player, ti, out)
  out = out or {}
  local own = {}
  for _, ch in ipairs(ti.chunks) do own[EV.ckey(ch.x, ch.y)] = true end
  local Y, surface, w = { 1, 0.85, 0 }, ti.t.surface, EV.V.BAND
  local function band(x1, y1, x2, y2)
    local ok, o = pcall(rendering.draw_rectangle, { color = Y, filled = true, left_top = { x1, y1 }, right_bottom = { x2, y2 },
      surface = surface, players = { player }, render_mode = "chart" })
    if ok then out[#out + 1] = o end
  end
  for _, ch in ipairs(ti.chunks) do
    local x, y = ch.x * 32, ch.y * 32
    if not own[EV.ckey(ch.x, ch.y - 1)] then band(x - w, y - w, x + 32 + w, y + w) end
    if not own[EV.ckey(ch.x, ch.y + 1)] then band(x - w, y + 32 - w, x + 32 + w, y + 32 + w) end
    if not own[EV.ckey(ch.x - 1, ch.y)] then band(x - w, y - w, x + w, y + 32 + w) end
    if not own[EV.ckey(ch.x + 1, ch.y)] then band(x + 32 - w, y - w, x + 32 + w, y + 32 + w) end
  end
  return out
end

-- Solid orange patrol route; width is in map pixels (32 per tile), so this is half the border band.
function EV.route_w(player, ti, width, out)
  out = out or {}
  local ok, path = pcall(function() return ti.t.get_patrol_path() end)
  if not (ok and path and #path > 1) then return out end
  local O, surface = { 0.85, 0.5, 0.2 }, ti.t.surface
  for i = 1, #path do
    local a, b = path[i], path[i % #path + 1]
    local ok2, o = pcall(rendering.draw_line, { color = O, width = width, from = { a.x or a[1], a.y or a[2] }, to = { b.x or b[1], b.y or b[2] },
      surface = surface, players = { player }, render_mode = "chart" })
    if ok2 then out[#out + 1] = o end
  end
  return out
end

function EV.route(player, ti, out)
  return EV.route_w(player, ti, EV.V.BAND * 32, out)
end

-- Demolisher: red dot when seen, predicted circle when estimated.
function EV.marks(player, surface, loc, out)
  out = out or {}
  if not (surface and loc and (loc.state == "seen" or loc.state == "est")) then return out end
  local function circ(args)
    args.surface, args.players, args.render_mode = surface, { player }, "chart"
    local ok, o = pcall(rendering.draw_circle, args)
    if ok then out[#out + 1] = o end
  end
  if loc.state == "seen" then
    circ { color = { 1, 0.3, 0.25 }, radius = 6, filled = true, target = { loc.x, loc.y } }
  else
    circ { color = { 0.16, 0.09, 0.03, 0.18 }, radius = loc.r, filled = true, target = { loc.x, loc.y } }   -- premultiplied alpha
    circ { color = { 0.91, 0.51, 0.16 }, radius = loc.r, filled = false, width = 2, target = { loc.x, loc.y } }
    circ { color = { 0.91, 0.51, 0.16 }, radius = 3, filled = false, width = 2, target = { loc.x, loc.y } }
  end
  return out
end

function EV.kill(list)
  for _, o in ipairs(list or {}) do if o.valid then o.destroy() end end
end

-- Drawings for the row selected in the tab (while the window is open and no map-view session runs).
function EV.tab_show(player, st, ti)
  EV.kill(st.vul_tab); EV.kill(st.vul_tab_mark)
  st.vul_tab, st.vul_tab_mark = nil, nil
  if st.vul_map then return end
  local view = st.evo_view
  local mm = view and view.vul and view.map
  if not (mm and mm.valid) then return end
  -- line widths are in map pixels (32 per tile); convert from screen pixels at the map's zoom
  local sc = player.display_scale or 1
  local px = 32 * sc / mm.zoom
  local out = {}
  if ti then
    EV.edges(player, ti, { 1, 0.85, 0 }, 3 * px, out)
    EV.route_w(player, ti, 1.5 * px, out)
    st.vul_tab = out
    EV.tab_mark(player, st, ti)
  else
    for _, t in ipairs(view.fr_list or {}) do EV.edges(player, t, { 0.45, 0.38, 0, 0.45 }, 1.5 * px, out) end
    st.vul_tab = out
  end
end

function EV.tab_redraw(player, st)
  local view = st.evo_view
  if not (view and view.vul) then return end
  EV.tab_show(player, st, view.sel_row and view.sel_row.ti or nil)
end

-- Territory edge as lines of a given width (map pixels).
function EV.edges(player, ti, color, width, out)
  local own = {}
  for _, ch in ipairs(ti.chunks) do own[EV.ckey(ch.x, ch.y)] = true end
  local surface = ti.t.surface
  local function line(a, b)
    local ok, o = pcall(rendering.draw_line, { color = color, width = width, from = a, to = b, surface = surface, players = { player }, render_mode = "chart" })
    if ok then out[#out + 1] = o end
  end
  for _, ch in ipairs(ti.chunks) do
    local x, y = ch.x * 32, ch.y * 32
    if not own[EV.ckey(ch.x, ch.y - 1)] then line({ x, y }, { x + 32, y }) end
    if not own[EV.ckey(ch.x, ch.y + 1)] then line({ x, y + 32 }, { x + 32, y + 32 }) end
    if not own[EV.ckey(ch.x - 1, ch.y)] then line({ x, y }, { x, y + 32 }) end
    if not own[EV.ckey(ch.x + 1, ch.y)] then line({ x + 32, y }, { x + 32, y + 32 }) end
  end
  return out
end

function EV.tab_mark(player, st, ti)
  EV.kill(st.vul_tab_mark)
  local u = ti.units[1]
  local loc = (u and u.valid) and EV.locate(player.force, u) or nil
  st.vul_tab_mark = EV.marks(player, ti.t.surface, loc)
end

function EV.vul_draw(player, st, ti)
  EV.vul_clear(st)
  st.vul_draw = EV.route(player, ti, EV.border(player, ti))
  st.vul_drawn = ti.idx
end

function EV.vul_marker(player, st, loc)
  EV.kill(st.vul_mark)
  local surface = game.surfaces[(st.vul_map and st.vul_map.surface) or (st.evo_view and st.evo_view.surface) or ""]
  st.vul_mark = EV.marks(player, surface, loc)
end

function EV.state_caption(loc)
  if loc.state == "seen" then return { "production-plus.vul-seen", fmt_duration(loc.age / 60) }, { 1, 0.42, 0.35 } end
  if loc.state == "est" then return { "production-plus.vul-est", fmt_duration(loc.age / 60) }, { 1, 0.7, 0.42 } end
  if loc.state == "lost" then return { "production-plus.vul-lost", fmt_duration(loc.age / 60) }, CLR.LABEL end
  return { "production-plus.vul-none" }, CLR.LABEL
end

EV.STATE_ORDER = { seen = 1, est = 2, lost = 3, none = 4 }

function EV.vul_build(f, player, st, surface)
  local fr = EV.frontier(player, surface)
  local view = { surface = surface.name, vul = true, rows = {} }
  st.evo_view = view
  local sub = f.children[1]
  if sub then
    local s = sub.add { type = "label", caption = { "production-plus.vul-summary", fr.total, fr.guarded, fr.cleared } }
    s.style.left_margin = 24
    s.style.font_color = CLR.LABEL
    local push = sub.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    local b = sub.add { type = "button", caption = { "production-plus.vul-map" }, tags = { pp = "vul_map" },
      tooltip = { "production-plus.vul-map-tooltip" } }
    b.style.minimal_width = 0
    b.enabled = st.vul_sel ~= nil
    view.map_btn = b
  end

  -- map
  local sel = st.vul_sel and fr.list[1] and nil
  for _, ti in ipairs(fr.list) do if ti.idx == st.vul_sel then sel = ti end end
  if not sel then st.vul_sel = nil end
  local box = sel and sel.box or fr.safe_box
  if not sel then
    -- whole frontier ring
    for _, ti in ipairs(fr.list) do
      box = { math.min(box[1], ti.box[1]), math.min(box[2], ti.box[2]), math.max(box[3], ti.box[3]), math.max(box[4], ti.box[4]) }
    end
  end
  -- list on the left, map on the right (like the spore-planet Enemy tab)
  local W, H = TG.TABLE_W - 16, TG.TABLE_H - 52
  local lw = math.floor((W - 8) / 2)
  local body = f.add { type = "flow", direction = "horizontal" }
  body.style.horizontal_spacing = 8
  body.style.padding = { 0, 8, 8, 8 }
  local left = body.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
  left.style.width = lw
  left.style.height = H
  left.style.padding = 8
  local mm = GB.map_frame(body, surface.index, W - 8 - lw, H, { raise_hover_events = true, tags = { pp = "vul_mm" } })
  EV.V.MW, EV.V.MH = W - 8 - lw - 4, H - 4
  view.map = mm
  view.home = box
  view.fr_list = fr.list
  if not EV.map_controls(mm) and sub then EV.map_buttons(sub) end
  EV.fit_map(mm, box, player)
  EV.tab_show(player, st, sel)

  -- list
  local stw = math.max(160, lw - 16 - 170 - 200 - 90 - 28 - 4 * 12 - 16)
  local cols = { { k = "name", w = 170 }, { k = "guard", w = 200 }, { k = "dist", w = 90 }, { k = "state", w = stw } }
  local hdr = left.add { type = "flow", direction = "horizontal" }
  hdr.style.padding = { 0, 0, 4, 8 }
  hdr.style.horizontal_spacing = 12
  st.vul_sort = st.vul_sort or { col = "dist", asc = true }
  for _, c in ipairs(cols) do
    local active = st.vul_sort.col == c.k
    local arrow = active and (st.vul_sort.asc and " [img=pp-sort-asc]" or " [img=pp-sort-desc]") or ""
    local l = hdr.add { type = "label", style = "caption_label", caption = { "", { "production-plus.vul-col-" .. c.k }, arrow },
      tooltip = { "production-plus.sort-tooltip" }, tags = { pp = "vul_sort", col = c.k } }
    l.style.width = c.w
    if not active then l.style.font_color = { 0.85, 0.85, 0.85 } end
  end
  local sp = left.add { type = "scroll-pane", style = "pp_table_scroll", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.horizontally_stretchable = true
  sp.style.vertically_stretchable = true
  if #fr.list == 0 then
    local l = sp.add { type = "label", caption = { "production-plus.vul-empty" } }
    l.style.padding = { 16, 16 }
    l.style.font_color = CLR.LABEL
  end

  local force = player.force
  local rows = {}
  for _, ti in ipairs(fr.list) do
    local u = ti.units[1]
    local loc = (u and u.valid) and EV.locate(force, u) or { state = "none" }
    rows[#rows + 1] = { ti = ti, u = u, loc = loc,
      name = net_place(player, { cx = ti.cx, cy = ti.cy, surface = surface.index }),
      guard = (u and u.valid) and u.prototype.name or "" }
  end
  local srt = st.vul_sort
  table.sort(rows, function(a, b)
    local x, y
    if srt.col == "name" then x, y = a.ti.cx * 1e6 + a.ti.cy, b.ti.cx * 1e6 + b.ti.cy
    elseif srt.col == "guard" then x, y = a.guard, b.guard
    elseif srt.col == "state" then x, y = EV.STATE_ORDER[a.loc.state], EV.STATE_ORDER[b.loc.state]
    else x, y = a.ti.dist or math.huge, b.ti.dist or math.huge end
    if x == y then return a.ti.idx < b.ti.idx end
    if srt.asc then return x < y end
    return x > y
  end)
  for _, r in ipairs(rows) do
    local ti = r.ti
    local fr2 = sp.add { type = "frame", style = "pp_row", tags = { pp = "vul_sel", idx = ti.idx },
      tooltip = { "production-plus.vul-sel-tooltip" } }
    fr2.style.horizontally_stretchable = true
    local row = fr2.add { type = "flow", direction = "horizontal", tags = { pp = "vul_sel", idx = ti.idx } }
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 12
    row.style.height = 40
    row.style.left_padding = 8
    local function lab(caption, w, color)
      local l = row.add { type = "label", caption = caption, tags = { pp = "vul_sel", idx = ti.idx } }
      l.style.width = w
      if color then l.style.font_color = color end
      return l
    end
    if ti.idx == st.vul_sel then
      fr2.style = "pp_cell_selected"
      fr2.style.horizontally_stretchable = true
    end
    local name_l = lab(r.name, 170, ti.idx == st.vul_sel and CLR.SELECTED_TEXT or nil)
    local g = row.add { type = "flow", direction = "horizontal", tags = { pp = "vul_sel", idx = ti.idx } }
    g.style.width = 200
    g.style.vertical_align = "center"
    if r.u and r.u.valid then
      EV.icon(g, "entity/" .. r.guard, 24)
      local gl = g.add { type = "label", caption = { "", EV.name(r.guard), #ti.units > 1 and (" ×" .. #ti.units) or "" }, tags = { pp = "vul_sel", idx = ti.idx } }
      gl.style.left_margin = 6
    end
    lab(ti.dist and { "production-plus.vul-tiles", ti.dist } or "—", 90)
    local cap, col = EV.state_caption(r.loc)
    local sl = lab(cap, stw, col)
    sl.tooltip = cap
    local mb = row.add { type = "sprite-button", style = "tool_button", tags = { pp = "vul_map", idx = ti.idx },
      sprite = pick_sprite("utility/map", "utility/center", "utility/search_icon"), tooltip = { "production-plus.vul-map-tooltip" } }
    mb.style.size = 28
    view.rows[#view.rows + 1] = { idx = ti.idx, u = r.u, label = sl, frame = fr2, name = name_l, ti = ti }
    if ti.idx == st.vul_sel then view.sel_row = view.rows[#view.rows] end
  end
end

-- Minimap zoom z shows z screen pixels per tile; its size is in GUI units (times display scale).
function EV.fit_map(mm, box, player)
  local sc = player and player.display_scale or 1
  local W, H = (EV.V.MW or TG.TABLE_W) * sc, (EV.V.MH or EV.V.MAP_H) * sc
  local tw, th = math.max(box[3] - box[1], 32), math.max(box[4] - box[2], 32)
  mm.position = { (box[1] + box[3]) / 2, (box[2] + box[4]) / 2 }
  mm.zoom = math.max(EV.V.Z_MIN, math.min(EV.V.Z_MAX, math.min(W / tw, H / th) / 1.15))
end

-- Zoom / pan / fit buttons over the map's top-right corner (falls back to the header if the map can't hold children).
function EV.map_controls(mm)
  local ok = pcall(function()
    local over = mm.add { type = "flow", direction = "horizontal" }
    over.style.width = EV.V.MW or TG.TABLE_W
    over.style.horizontal_align = "right"
    over.style.padding = { 6, 8, 0, 0 }
    over.ignored_by_interaction = false
    local box = over.add { type = "frame", style = "slot_window_frame", direction = "vertical" }
    EV.map_buttons(box)
  end)
  return ok
end

function EV.map_buttons(parent)
  local function btn(row, sprite, caption, tags, tip)
    local b = row.add { type = "button", style = "tool_button", caption = caption, tags = tags, tooltip = tip }
    b.style.size = 28
    b.style.padding = 0
    b.style.font = "default-bold"
    return b
  end
  local r1 = parent.add { type = "flow", direction = "horizontal" }
  r1.style.horizontal_spacing = 2
  btn(r1, nil, "+", { pp = "vul_zoom", dir = 1 }, { "production-plus.vul-zoom-in" })
  btn(r1, nil, "−", { pp = "vul_zoom", dir = -1 }, { "production-plus.vul-zoom-out" })
  btn(r1, nil, "▲", { pp = "vul_pan", dx = 0, dy = -1 }, { "production-plus.vul-pan" })
  btn(r1, nil, "▼", { pp = "vul_pan", dx = 0, dy = 1 }, { "production-plus.vul-pan" })
  btn(r1, nil, "◀", { pp = "vul_pan", dx = -1, dy = 0 }, { "production-plus.vul-pan" })
  btn(r1, nil, "▶", { pp = "vul_pan", dx = 1, dy = 0 }, { "production-plus.vul-pan" })
  local f = btn(r1, nil, { "production-plus.vul-fit" }, { pp = "vul_fit" }, { "production-plus.vul-fit-tooltip" })
  f.style.width = 40
end

function EV.map_zoom(player, st, dir)
  local view = st.evo_view
  local mm = view and view.vul and view.map
  if not (mm and mm.valid) then return end
  local z = mm.zoom * (dir > 0 and 1.4 or 1 / 1.4)
  mm.zoom = math.max(EV.V.Z_MIN, math.min(EV.V.Z_MAX, z))   -- position untouched: stays centred
  EV.tab_redraw(player, st)
end

function EV.map_pan(player, st, dx, dy)
  local view = st.evo_view
  local mm = view and view.vul and view.map
  if not (mm and mm.valid) then return end
  local sc = player.display_scale or 1
  local tiles_w, tiles_h = (EV.V.MW or TG.TABLE_W) * sc / mm.zoom, (EV.V.MH or EV.V.MAP_H) * sc / mm.zoom
  local p = mm.position
  mm.position = { (p.x or p[1]) + dx * tiles_w / 4, (p.y or p[2]) + dy * tiles_h / 4 }
end

function EV.map_fit(player, st)
  local view = st.evo_view
  if not (view and view.vul and view.map and view.map.valid) then return end
  local sr = view.sel_row
  EV.fit_map(view.map, sr and sr.ti.box or view.home, player)
  EV.tab_redraw(player, st)
end

-- Select / deselect in place, so the list keeps its scroll position.
function EV.vul_select(player, st, idx)
  local view = st.evo_view
  if not (view and view.vul) then return end
  st.vul_sel = (st.vul_sel ~= idx) and idx or nil
  view.sel_row = nil
  for _, r in ipairs(view.rows) do
    local on = r.idx == st.vul_sel
    if r.frame.valid then
      r.frame.style = on and "pp_cell_selected" or "pp_row"
      r.frame.style.horizontally_stretchable = true
      r.name.style.font_color = on and CLR.SELECTED_TEXT or CLR.WHITE
    end
    if on then view.sel_row = r end
  end
  local sr = view.sel_row
  if view.map and view.map.valid then EV.fit_map(view.map, sr and sr.ti.box or view.home, player) end
  EV.tab_show(player, st, sr and sr.ti or nil)
  if view.map_btn and view.map_btn.valid then view.map_btn.enabled = sr ~= nil end
end

-- "Show in map view": open the remote map on the territory and draw only there.
-- The drawings live for the map-view session and are removed when the player leaves it.
function EV.find_ti(player, surface, cx, cy)
  local fr = EV.frontier(player, surface)
  for _, ti in ipairs(fr.list) do if ti.cx == cx and ti.cy == cy then return ti end end
end

-- Move the remote map to one territory and draw only that one.
function EV.vul_go(player, st, e, stay)
  local m = st.vul_map
  local surface = m and game.surfaces[m.surface]
  if not surface then return false end
  local ti = EV.find_ti(player, surface, e.cx, e.cy)
  if not ti then return false end
  local box = ti.box
  local ok = stay or pcall(function()
    player.set_controller { type = defines.controllers.remote, position = { (box[1] + box[3]) / 2, (box[2] + box[4]) / 2 }, surface = surface }
  end)
  if not ok then return false end
  if not stay then pcall(function()
    local res = player.display_resolution
    local z = math.min(res.width / ((box[3] - box[1]) * 32), res.height / ((box[4] - box[2]) * 32)) * 0.8
    GB.ZL.zoom(player, math.max(0.02, math.min(1, z)))
  end) end
  local u = ti.units[1]
  if u and not u.valid then u = nil end
  m.cur, m.unit = e.cx .. "," .. e.cy, u
  EV.vul_draw(player, st, ti)
  if u then EV.sight(player.force, u) end
  EV.vul_marker(player, st, u and EV.locate(player.force, u) or nil)
  return true
end

-- "Show in map view": open the remote map on the territory and draw only there.
-- The drawings and the territory panel live for the map-view session.
function EV.vul_open_map(player, st, idx)
  local view = st.evo_view
  if not (view and view.vul) then return end
  idx = idx or st.vul_sel
  local order, pick = {}, nil
  for _, x in ipairs(view.rows) do
    local e = { cx = x.ti.cx, cy = x.ti.cy, name = x.name.valid and x.name.caption or "", dist = x.ti.dist }
    order[#order + 1] = e
    if x.idx == idx then pick = e end
  end
  if not pick then return end
  if st.vul_sel ~= idx then EV.vul_select(player, st, idx) end
  if st.vul_map then EV.vul_clear(st) end
  if st.gr_map then GR.finish(player, st) end
  if st.tr_map then LG.tr_finish(player, st) end
  EV.kill(st.vul_tab); EV.kill(st.vul_tab_mark)
  st.vul_tab, st.vul_tab_mark = nil, nil
  st.vul_map = { surface = view.surface, started = game.tick, order = order }
  if not EV.vul_go(player, st, pick) then st.vul_map = nil; return end
  storage.vul_map_players = storage.vul_map_players or {}
  storage.vul_map_players[player.index] = true
  EV.panel_build(player, st)
end

-- Territories from the overlay panel: same session, built straight from the frontier.
function EV.vul_open_overlay(player, st, surface)
  local fr = EV.frontier(player, surface)
  if #fr.list == 0 then player.print { "production-plus.ov-none", { "production-plus.ov-territory" } } return end
  local list = {}
  for _, ti in ipairs(fr.list) do list[#list + 1] = ti end
  table.sort(list, function(a, b) return (a.dist or math.huge) < (b.dist or math.huge) end)
  local order = {}
  for _, ti in ipairs(list) do
    order[#order + 1] = { cx = ti.cx, cy = ti.cy, dist = ti.dist,
      name = net_place(player, { cx = ti.cx, cy = ti.cy, surface = surface.index }) }
  end
  if st.vul_map then EV.vul_clear(st) end
  if st.gr_map then GR.finish(player, st) end
  if st.tr_map then LG.tr_finish(player, st) end
  EV.kill(st.vul_tab); EV.kill(st.vul_tab_mark)
  st.vul_tab, st.vul_tab_mark = nil, nil
  st.vul_map = { surface = surface.name, started = game.tick, order = order }
  if not EV.vul_go(player, st, order[1], true) then st.vul_map = nil; return end   -- no focusing
  storage.vul_map_players = storage.vul_map_players or {}
  storage.vul_map_players[player.index] = true
  EV.panel_build(player, st)
  GR.ov_refresh(player)
end

-- Territory panel, beside the game's surface list in map view.
EV.P = { NAME = "pp_vul_panel", X = 268, Y = 41, Y_TOP = 100, W = 240, ROWS = 8, ROW_H = 28 }

function EV.panel_close(player, st)
  local f = player.gui.screen[EV.P.NAME]
  if f and f.valid then f.destroy() end
  if st then st.vul_panel, st.gr_panel = nil, nil end
end

function EV.panel_place(player, f)
  local sc = player.display_scale or 1
  -- right of the surfaces list; below the mod button bar if one is showing
  local top = EV.P.Y
  for _, c in pairs(player.gui.top.children) do if c.visible then top = EV.P.Y_TOP break end end
  -- always the same spot beside the surfaces list, whatever else is open
  f.location = { math.floor(EV.P.X * sc), math.floor(top * sc) }
end

function EV.panel_build(player, st)
  EV.panel_close(player, st)
  local m = st.vul_map
  if not m then return end
  local f = player.gui.screen.add { type = "frame", name = EV.P.NAME, direction = "vertical" }
  f.style.width = EV.P.W
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.style.vertical_align = "center"
  bar.style.horizontal_spacing = 4
  bar.add { type = "label", style = "frame_title", caption = { "production-plus.vul-panel" }, ignored_by_interaction = true }
  local push = bar.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = pick_sprite("utility/speed_up", "utility/up_arrow", "utility/questionmark"),
    tags = { pp = "vul_step", dir = -1 }, tooltip = { "production-plus.vul-prev" } }
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = pick_sprite("utility/speed_down", "utility/down_arrow", "utility/questionmark"),
    tags = { pp = "vul_step", dir = 1 }, tooltip = { "production-plus.vul-next" } }
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "vul_close" } }
  local inner = f.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  local sp = inner.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = EV.P.ROWS * EV.P.ROW_H
  sp.style.width = EV.P.W - 24
  local rows = {}
  for i, e in ipairs(m.order) do
    local key = e.cx .. "," .. e.cy
    local on = key == m.cur
    local fr = sp.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = { pp = "vul_pick", i = i } }
    fr.style.width = EV.P.W - 36
    local row = fr.add { type = "flow", direction = "horizontal", tags = { pp = "vul_pick", i = i } }
    row.style.height = EV.P.ROW_H - 4
    row.style.vertical_align = "center"
    row.style.left_padding = 6
    local dot = row.add { type = "label", caption = "●", tags = { pp = "vul_pick", i = i } }
    dot.style.width = 14
    local nm = row.add { type = "label", caption = e.name, tags = { pp = "vul_pick", i = i } }
    nm.style.horizontally_stretchable = true
    nm.style.maximal_width = EV.P.W - 110
    if on then nm.style.font_color = CLR.SELECTED_TEXT end
    local d = row.add { type = "label", caption = e.dist and { "production-plus.vul-tiles", e.dist } or "—", tags = { pp = "vul_pick", i = i } }
    d.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
    d.style.right_padding = 6
    rows[i] = { frame = fr, dot = dot, name = nm, dist = d, key = key }
  end
  st.vul_panel = rows
  EV.panel_place(player, f)
  EV.panel_states(player, st)
  if m.cur then
    for _, r in ipairs(rows) do if r.key == m.cur then pcall(function() sp.scroll_to_element(r.frame) end) end end
  end
end

-- Seen / estimated / lost dot per row (cheap; runs a few times a second).
function EV.panel_states(player, st)
  local rows, m = st.vul_panel, st.vul_map
  if not (rows and m) then return end
  local pf = player.gui.screen[EV.P.NAME]
  if pf and pf.valid then EV.panel_place(player, pf) end
  local surface = game.surfaces[m.surface]
  if not surface then return end
  local fr = EV.frontier(player, surface)
  local by = {}
  for _, ti in ipairs(fr.list) do by[ti.cx .. "," .. ti.cy] = ti end
  for _, r in ipairs(rows) do
    if r.dot.valid then
      local ti = by[r.key]
      local u = ti and ti.units[1]
      local loc = (u and u.valid) and EV.locate(player.force, u) or { state = "none" }
      local _, col = EV.state_caption(loc)
      r.dot.caption = loc.state == "seen" and "●" or loc.state == "est" and "◌" or "○"
      r.dot.style.font_color = col
      local cap = EV.state_caption(loc)
      r.dot.tooltip = cap
    end
  end
end

function EV.panel_pick(player, st, i, stay)
  local m = st.vul_map
  local e = m and m.order[i]
  if not e then return end
  EV.vul_clear(st)
  if EV.vul_go(player, st, e, stay) then
    for _, r in ipairs(st.vul_panel or {}) do
      if r.frame.valid then
        local on = r.key == m.cur
        r.frame.style = on and "pp_cell_selected" or "pp_row"
        r.frame.style.width = EV.P.W - 36
        r.name.style.font_color = on and CLR.SELECTED_TEXT or CLR.WHITE
        r.dist.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
        if on then pcall(function() r.frame.parent.scroll_to_element(r.frame) end) end
      end
    end
  end
end

function EV.panel_step(player, st, dir)
  local m = st.vul_map
  if not (m and #m.order > 0) then return end
  local cur = 0
  for i, e in ipairs(m.order) do if (e.cx .. "," .. e.cy) == m.cur then cur = i end end
  local n = #m.order
  local i = cur == 0 and (dir > 0 and 1 or n) or ((cur - 1 + dir) % n + 1)
  EV.panel_pick(player, st, i)
end

-- Map clicks: noted now, acted on next tick so clicks on windows can be thrown away.
function EV.map_click(e)
  local st = get_state(e.player_index)
  if not ((st.vul_map or st.gr_map or st.tr_map) and e.cursor_position) then return end
  -- over any GUI (a panel, its buttons, an open drop-down list): not a map click. The GUI's
  -- own click comes on release, a few ticks later, so the tick check below can miss it.
  if e.in_gui then return end
  st.vul_click = { tick = e.tick, x = e.cursor_position.x, y = e.cursor_position.y }
  storage.vul_clicks = storage.vul_clicks or {}
  storage.vul_clicks[e.player_index] = true
end

function EV.click_tick(tick)
  local pend = storage.vul_clicks
  if not (pend and next(pend)) then return end
  for index in pairs(pend) do
    local player = game.get_player(index)
    local st = get_state(index)
    local c = st.vul_click
    if c and tick > c.tick then
      pend[index], st.vul_click = nil, nil
      local m = st.vul_map or st.gr_map or st.tr_map
      local ok = player and player.valid and m and st.gui_click_tick ~= c.tick
        and player.controller_type == defines.controllers.remote
        and player.surface and player.surface.name == m.surface
        and not (player.cursor_stack and player.cursor_stack.valid_for_read) and not player.cursor_ghost
      if ok and st.tr_map then
        LG.tr_click(player, st, c.x, c.y)
      elseif ok and st.gr_map then
        GR.click_at(player, st, c.x, c.y)
      elseif ok then
        local surface = game.surfaces[m.surface]
        local cx, cy = math.floor(c.x / 32), math.floor(c.y / 32)
        local fr = EV.frontier(player, surface)
        local by = {}
        for _, ti in ipairs(fr.list) do by[ti.cx .. "," .. ti.cy] = ti end
        for i, e in ipairs(m.order) do
          local ti = by[e.cx .. "," .. e.cy]
          local hit = false
          if ti then for _, ch in ipairs(ti.chunks) do if ch.x == cx and ch.y == cy then hit = true break end end end
          if hit then
            if m.cur ~= (e.cx .. "," .. e.cy) then EV.panel_pick(player, st, i, true) end
            break
          end
        end
      end
    elseif not c then
      pend[index] = nil
    end
  end
end

script.on_event("pp-map-click", function(e)
  EV.map_click(e)
end)
script.on_event("pp-map-shift-click", function(e)
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  if not (player and st.tr_map and player.controller_type == defines.controllers.remote) then return end
  if e.in_gui then return end
  if (player.cursor_stack and player.cursor_stack.valid_for_read) or player.cursor_ghost then return end
  local ent = player.selected
  if not (ent and ent.valid) then return end
  st.tr_skip = e.tick   -- on_gui_opened lets this one through
  pcall(function() player.opened = ent end)
end)

-- Mouse wheel over the tab's map zooms it (the wheel isn't taken from anything else).
function EV.wheel(e, dir)
  local st = get_state(e.player_index)
  if not st.vul_mm_hover then return end
  local view = st.evo_view
  if not (view and view.vul and view.map and view.map.valid) then st.vul_mm_hover = nil return end
  EV.map_zoom(game.get_player(e.player_index), st, dir)
end
script.on_event("pp-wheel-in", function(e) if not KIND.graph_wheel(e, 1) then EV.wheel(e, 1) end end)
script.on_event("pp-wheel-out", function(e) if not KIND.graph_wheel(e, -1) then EV.wheel(e, -1) end end)
script.on_event("pp-wheel-pan-up", function(e) KIND.graph_wheel(e, 1, true) end)
script.on_event("pp-wheel-pan-down", function(e) KIND.graph_wheel(e, -1, true) end)

---------------------------------------------------------------------------
-- Group sessions (power producers/consumers, pollution sources, spawners):
-- boxes stay while you're in map view, with a Groups panel beside the surfaces list.
---------------------------------------------------------------------------
GR.W, GR.W_SEL = 4, 8          -- box widths in the world view (map pixels, 32 per tile)
GR.WM, GR.WM_SEL = 16, 32       -- bolder on the map: half a tile, and a full tile when selected
GR.FILL, GR.FILL_SEL = 0.16, 0.24   -- see-through fill on the map (alpha)

-- Colours are premultiplied: scale rgb by alpha.
function GR.tint(c, a)
  return { (c[1] or c.r) * a, (c[2] or c.g) * a, (c[3] or c.b) * a, a }
end
GR.YELLOW = { 1, 0.85, 0 }
GR.IDLE = { 0.7, 0.7, 0.66 }   -- idle power groups (dashed)

function GR.clear(st)
  EV.kill(st.gr_draw)
  st.gr_draw, st.gr_text = nil, nil
end

function GR.finish(player, st)
  if not st then return end
  GR.clear(st)
  st.gr_map = nil
  if player then EV.panel_close(player, st) end
  if storage.gr_players and player then storage.gr_players[player.index] = nil end
  if player and player.valid then GR.ov_refresh(player) end
end

-- s = { key, kind = "box"|"point", surface, color, title, label, groups = { {x1,y1,x2,y2,count} or {x,y} } }
function GR.start(player, st, s)
  if #s.groups == 0 then return end
  local old = st.gr_map
  if old and old.key == s.key and old.surface == s.surface then
    GR.pick(player, st, (old.cur % #old.groups) + 1)   -- clicking the same button again: next group
    return
  end
  if st.vul_map or st.vul_panel then EV.vul_end(player, st) end
  if st.tr_map then LG.tr_finish(player, st) end
  GR.finish(player, st)
  s.cur = 1
  st.gr_map = s
  storage.gr_players = storage.gr_players or {}
  storage.gr_players[player.index] = true
  GR.pick(player, st, 1, s.ov and true or "fit")   -- overlay panel: no focusing, just the overlay
  GR.panel_build(player, st)
end

function GR.bounds(g)
  if g.x1 then return g.x1, g.y1, g.x2, g.y2 end
  local r = g.r or 20
  return g.x - r, g.y - r, g.x + r, g.y + r
end

function GR.draw(player, st)
  GR.clear(st)
  st.gr_text = nil
  local m = st.gr_map
  local surface = m and game.surfaces[m.surface]
  if not surface then return end
  local out = {}
  st.gr_draw = out
  local n = #m.groups
  for i, g in ipairs(m.groups) do
    local sel = i == m.cur
    local color = sel and GR.YELLOW or (g.idle and GR.IDLE or m.color)
    for _, mode in ipairs((g.only_sel and not sel) and {} or { "game", "chart" }) do
      pcall(function()
        if g.x1 and g.idle then
          -- idle power group: dashed outline, same see-through fill
          local w = mode == "chart" and (sel and GR.WM_SEL or GR.WM) or (sel and GR.W_SEL or GR.W)
          if mode == "chart" then
            out[#out + 1] = rendering.draw_rectangle { color = GR.tint(color, sel and GR.FILL_SEL or GR.FILL), filled = true,
              left_top = { g.x1 - 1, g.y1 - 1 }, right_bottom = { g.x2 + 1, g.y2 + 1 },
              surface = surface, players = { player }, render_mode = mode }
          end
          local c = { { g.x1 - 1, g.y1 - 1 }, { g.x2 + 1, g.y1 - 1 }, { g.x2 + 1, g.y2 + 1 }, { g.x1 - 1, g.y2 + 1 } }
          local span = math.max(g.x2 - g.x1, g.y2 - g.y1)
          local dash = math.max(1.5, span / 24)
          for k = 1, 4 do
            out[#out + 1] = rendering.draw_line { color = color, width = w, from = c[k], to = c[k % 4 + 1],
              dash_length = dash, gap_length = dash * 0.7, surface = surface, players = { player }, render_mode = mode }
          end
        elseif g.x1 then
          local w = mode == "chart" and (sel and GR.WM_SEL or GR.WM) or (sel and GR.W_SEL or GR.W)
          if mode == "chart" then
            out[#out + 1] = rendering.draw_rectangle { color = GR.tint(color, sel and GR.FILL_SEL or GR.FILL), filled = true,
              left_top = { g.x1 - 1, g.y1 - 1 }, right_bottom = { g.x2 + 1, g.y2 + 1 },
              surface = surface, players = { player }, render_mode = mode }
          end
          out[#out + 1] = rendering.draw_rectangle { color = color, width = w, filled = false,
            left_top = { g.x1 - 1, g.y1 - 1 }, right_bottom = { g.x2 + 1, g.y2 + 1 },
            surface = surface, players = { player }, render_mode = mode }
        else
          local w = mode == "chart" and (sel and GR.WM_SEL or GR.WM) or (sel and GR.W_SEL or GR.W)
          if mode == "chart" then
            out[#out + 1] = rendering.draw_circle { color = GR.tint(color, sel and GR.FILL_SEL or GR.FILL), radius = g.r or (sel and 8 or 5),
              filled = true, target = { g.x, g.y }, surface = surface, players = { player }, render_mode = mode }
          end
          out[#out + 1] = rendering.draw_circle { color = color, radius = g.r or (sel and 8 or 5), width = w,
            filled = false, target = { g.x, g.y }, surface = surface, players = { player }, render_mode = mode }
        end
        do
          local x1, y1 = GR.bounds(g)
          local text = m.power and GR.power_text(g, i, n, sel)
            or m.raft and { g.idle and "production-plus.gr-raft-label-radar" or "production-plus.gr-raft-label", i, n, g.count, short(g.spores or 0) }
            or m.kind == "base" and { "production-plus.gr-base-label", i, n, g.count, g.inside }
            or m.kind == "point" and { "production-plus.pt-spawner-label", i, n }
            or m.ov == "pollution" and g.pm and { "production-plus.gr-pol-label", g.label or m.label, i, n, g.count or 0, fmt_amount(g.pm) }
            or { "production-plus.net-cluster-label", g.label or m.label, i, n, g.count or 0 }
          out[#out + 1] = rendering.draw_text { text = text, color = color, target = { g.x1 and (x1 - 1) or (g.x - (g.r or 8)), g.y1 and (y1 - 4) or (g.y - (g.r or 8) - 3) },
            scale = sel and 3 or 2, surface = surface, players = { player }, render_mode = mode, scale_with_zoom = true,
            use_rich_text = true }
          if m.power then
            st.gr_text = st.gr_text or {}
            st.gr_text[#st.gr_text + 1] = { obj = out[#out], i = i }
          end
        end
      end)
    end
  end
end

function GR.power_text(g, i, n, sel)
  local w = fmt_power(GR.power_of(g))
  if g.idle then
    if sel then return { "production-plus.gr-power-idle-label", g.label or "", i, n, g.count or 0, w } end
    return { "production-plus.gr-power-idle-short", g.label or "", g.count or 0, w }
  end
  if sel then return { "production-plus.gr-power-label", g.label or "", i, n, g.count or 0, w } end
  return { "production-plus.gr-power-short", g.label or "", g.count or 0, w }
end

-- Power groups: refresh the watts on the map labels and panel rows once a second.
function GR.power_tick(player, st)
  local m = st.gr_map
  if not (m and m.power) then return end
  local n = #m.groups
  for _, t in ipairs(st.gr_text or {}) do
    if t.obj.valid then t.obj.text = GR.power_text(m.groups[t.i], t.i, n, t.i == m.cur) end
  end
  for i, r in ipairs(st.gr_panel or {}) do
    if r.name.valid then r.name.caption = GR.row_caption(m, m.groups[i], i) end
  end
end

function GR.row_caption(m, g, i)
  if m.power then
    return { g.idle and "production-plus.gr-row-power-idle" or "production-plus.gr-row-power", i, g.label or "", g.count or 0, fmt_power(GR.power_of(g)) }
  end
  if m.raft then return { g.idle and "production-plus.gr-row-raft-radar" or "production-plus.gr-row-raft", i, g.count, short(g.spores or 0) } end
  return m.kind == "base" and { "production-plus.gr-row-base", i, g.count, g.inside }
    or m.kind == "point" and { "production-plus.gr-row-spawner", i }
    or g.label and m.ov == "pollution" and g.pm and { "production-plus.gr-row-pol", i, g.label, g.count or 0, fmt_amount(g.pm) }
    or g.label and m.ov and { "production-plus.gr-row-named", i, g.label, g.count or 0 }
    or { "production-plus.gr-row", i, g.count or 0 }
end

-- Select group i; stay = keep the map where it is (map clicks).
function GR.pick(player, st, i, stay)
  local m = st.gr_map
  local g = m and m.groups[i]
  if not g then return end
  m.cur = i
  if stay == "fit" then
    local x1, y1, x2, y2 = GR.bounds(g)
    PT.focus(player, game.surfaces[m.surface], x1, y1, x2, y2, g.x1 and 30 or 0)
  elseif not stay then
    -- panel / arrows: centre only, keep your zoom
    local x1, y1, x2, y2 = GR.bounds(g)
    pcall(function()
      player.set_controller { type = defines.controllers.remote, position = { (x1 + x2) / 2, (y1 + y2) / 2 }, surface = game.surfaces[m.surface] }
    end)
  end
  GR.draw(player, st)
  for k, r in ipairs(st.gr_panel or {}) do
    if r.frame.valid then
      local on = k == i
      r.frame.style = on and "pp_cell_selected" or "pp_row"
      r.frame.style.width = EV.P.W - 36
      r.name.style.font_color = on and CLR.SELECTED_TEXT or CLR.WHITE
      r.dist.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
      if on then pcall(function() r.frame.parent.scroll_to_element(r.frame) end) end
    end
  end
end

function GR.step(player, st, dir)
  local m = st.gr_map
  if not m then return end
  local n = #m.groups
  GR.pick(player, st, (m.cur - 1 + dir) % n + 1)
end

function GR.dist_caption(player, m, g)
  local ok, pos, surf = pcall(function() return player.physical_position, player.physical_surface end)
  if not (ok and pos and surf and surf.name == m.surface) then return "—" end
  local x1, y1, x2, y2 = GR.bounds(g)
  local dx, dy = (x1 + x2) / 2 - pos.x, (y1 + y2) / 2 - pos.y
  local d = math.sqrt(dx * dx + dy * dy)
  return d < 1000 and { "production-plus.gr-m", math.floor(d + 0.5) } or { "production-plus.gr-km", string.format("%.1f", d / 1000) }
end

function GR.panel_build(player, st)
  EV.panel_close(player, st)
  local m = st.gr_map
  if not m then return end
  local f = player.gui.screen.add { type = "frame", name = EV.P.NAME, direction = "vertical" }
  f.style.width = EV.P.W
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.style.vertical_align = "center"
  bar.style.horizontal_spacing = 4
  bar.add { type = "label", style = "frame_title", caption = { "production-plus.gr-panel" }, ignored_by_interaction = true }
  local push = bar.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = pick_sprite("utility/speed_up", "utility/up_arrow", "utility/questionmark"),
    tags = { pp = "gr_step", dir = -1 }, tooltip = { "production-plus.gr-prev" } }
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = pick_sprite("utility/speed_down", "utility/down_arrow", "utility/questionmark"),
    tags = { pp = "gr_step", dir = 1 }, tooltip = { "production-plus.gr-next" } }
  if m.power and (m.hidden or 0) + (m.all and 1 or 0) > 0 then
    local ab = bar.add { type = "sprite-button", style = "frame_action_button",
      sprite = pick_sprite("utility/search", "utility/search_icon", "utility/questionmark"), tags = { pp = "gr_all" },
      tooltip = { m.all and "production-plus.gr-all-off-tooltip" or "production-plus.gr-all-tooltip", m.hidden or 0 } }
    if m.all then pcall(function() ab.toggled = true end) end
  end
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "gr_close" } }
  local title = m.title
  if m.power and (m.hidden or 0) > 0 then title = { "production-plus.gr-hidden", title, #m.groups, m.hidden } end
  local sub = f.add { type = "label", caption = title }
  sub.style.font_color = CLR.LABEL
  sub.style.maximal_width = EV.P.W - 16
  sub.style.bottom_padding = 4
  local inner = f.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  local sp = inner.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = EV.P.ROWS * EV.P.ROW_H
  sp.style.width = EV.P.W - 24
  local rows = {}
  for i, g in ipairs(m.groups) do
    local on = i == m.cur
    local tags = { pp = "gr_pick", i = i }
    local fr = sp.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tags }
    fr.style.width = EV.P.W - 36
    local row = fr.add { type = "flow", direction = "horizontal", tags = tags }
    row.style.height = EV.P.ROW_H - 4
    row.style.vertical_align = "center"
    row.style.left_padding = 6
    local cap = GR.row_caption(m, g, i)
    local nm = row.add { type = "label", caption = cap, tags = tags }
    nm.style.horizontally_stretchable = true
    nm.style.maximal_width = EV.P.W - 100
    if on then nm.style.font_color = CLR.SELECTED_TEXT end
    local d = row.add { type = "label", caption = GR.dist_caption(player, m, g), tags = tags }
    d.style.font_color = on and CLR.SELECTED_TEXT or CLR.LABEL
    d.style.right_padding = 6
    rows[i] = { frame = fr, name = nm, dist = d }
  end
  st.gr_panel = rows
  EV.panel_place(player, f)
end

-- Ends the session when the player leaves map view or changes planet; keeps the panel in place.
function GR.tick(tick)
  local gp = storage.gr_players
  if not (gp and next(gp)) or tick % EV.V.SEL_EVERY ~= 0 then return end
  for index in pairs(gp) do
    local player = game.get_player(index)
    local st = player and get_state(index)
    local m = st and st.gr_map
    local in_map = m and player.connected and player.controller_type == defines.controllers.remote
      and player.surface and player.surface.name == m.surface
    if not in_map then
      if st then GR.finish(player, st) end
      gp[index] = nil
    elseif tick % 60 == 0 then
      local pf = player.gui.screen[EV.P.NAME]
      if pf and pf.valid then EV.panel_place(player, pf) end
      GR.power_tick(player, st)
      if m.raft and tick % GB.RAFT_EVERY == 0 then GB.ov_rafts_update(player, st) end
    end
  end
end

-- Map click inside a box (or circle) selects that group. Where groups overlap, the
-- smallest is picked first and each further click there steps to the next one under the cursor.
function GR.click_at(player, st, x, y)
  local m = st.gr_map
  if not m then return end
  local hits = {}
  for i, g in ipairs(m.groups) do
    local hit, area
    if g.x1 then
      hit = x >= g.x1 - 1 and x <= g.x2 + 1 and y >= g.y1 - 1 and y <= g.y2 + 1
      area = (g.x2 - g.x1 + 2) * (g.y2 - g.y1 + 2)
    else
      local r = g.r or 10
      hit = (x - g.x) ^ 2 + (y - g.y) ^ 2 <= r * r
      area = r * r * 3.1416
    end
    if hit and not (g.only_sel and i ~= m.cur) then hits[#hits + 1] = { i = i, area = area } end
  end
  if #hits == 0 then return end
  table.sort(hits, function(a, b) if a.area ~= b.area then return a.area < b.area end return a.i < b.i end)
  local pick = hits[1].i
  for k, h in ipairs(hits) do
    if h.i == m.cur then pick = hits[k % #hits + 1].i break end
  end
  if pick ~= m.cur then GR.pick(player, st, pick, true) end
end

---------------------------------------------------------------------------
-- Overlay panel: under the vanilla map-view toggles, only while in map view.
-- Each toggle opens one overlay (all groups of its kind) for the planet you're viewing.
---------------------------------------------------------------------------
GR.OV = { NAME = "pp_overlay", W = 254, RIGHT = 12, Y = 307, EVERY = 30, BTN = 40, SLOTS = 6, MODE_EVERY = 5 }
-- world view shows the minimap where the panel sits: the panel turns into a column left of it
GR.OV.MINI = { TOP = 176, W = 254, RIGHT = 12, GAP = 8 }
-- map closed (traffic overlay kept on): no remote view title bar, so the minimap sits 40 px
-- higher, and its frame ~3 px further right (measured in game)
GR.OV.MINI.OUT = { DX = 10, DY = -56 }   -- (and 16 px more up: bottom level with the minimap's, measured)

-- "map" (chart) or "world" (the minimap is showing).
-- Cog setting: keep the panel as the column beside the minimap in map view too.
function GR.ov_column(player)
  local v = false
  pcall(function() v = player.mod_settings["pp-ov-column"].value end)
  return v == true
end

-- Traffic overlay kept on with the map closed: the panel stays up as the column beside the
-- minimap, with its collapse button.
function GR.ov_away(player) return LG.tr_away(player, get_state(player.index)) end

-- The column beside the minimap gets the collapse button: cog setting on, or map closed.
function GR.ov_has_collapse(player) return GR.ov_column(player) or GR.ov_away(player) end

function GR.ov_collapsed(player)
  if not GR.ov_has_collapse(player) then return false end
  local v = false
  pcall(function() v = player.mod_settings["pp-ov-collapsed"].value end)
  return v == true
end

function GR.ov_mode(player)
  if GR.ov_column(player) then return "world" end
  local mode
  pcall(function() mode = player.render_mode end)
  -- remote view zoomed in past the map shows the world as "chart_zoomed_in" (with the minimap)
  if mode == nil or mode == defines.render_mode.chart then return "map" end
  return "world"
end
GR.OV.KINDS = {
  { k = "pollution", sprites = { "airborne-pollutant/pollution", "utility/show_pollution_in_map_view", "item/coal" } },
  { k = "bases", sprites = { "entity/biter-spawner" } },
  { k = "producers", sprites = { "entity/steam-engine", "utility/electricity_icon" } },
  { k = "consumers", sprites = { "entity/assembling-machine-2", "utility/electricity_icon_unplugged" } },
  { k = "territory", sprites = { "entity/small-demolisher", "utility/show_enemy_in_map_view", "entity/medium-worm-turret" } },
  { k = "traffic", sprites = { "entity/logistic-robot", "item/logistic-robot" } },
}

function GR.ov_active(st)
  if st.vul_map then return "territory" end
  if st.tr_map then return "traffic" end
  return st.gr_map and st.gr_map.ov or nil
end

-- Cog setting: no overlay panel at all.
function GR.ov_hidden(player)
  local v = false
  pcall(function() v = player.mod_settings["pp-ov-hidden"].value end)
  return v == true
end

-- Switch off whatever overlay is on (used when the panel is hidden).
function GR.ov_end(player, st)
  local k = GR.ov_active(st)
  if storage.ov_wait then storage.ov_wait[player.index] = nil end
  if not k then return end
  if k == "territory" then EV.vul_end(player, st)
  elseif k == "traffic" then LG.tr_finish(player, st)
  else GR.finish(player, st) end
end

function GR.ov_build(player)
  local old = player.gui.screen[GR.OV.NAME]
  if old and old.valid then old.destroy() end
  local olde = player.gui.screen[GR.OV.EXP_NAME]
  if olde and olde.valid then olde.destroy() end
  local oldw = player.gui.screen[GR.OV.WING_NAME]
  if oldw and oldw.valid then oldw.destroy() end
  if GR.ov_hidden(player) then return end
  local st = get_state(player.index)
  local away = GR.ov_away(player)
  local surface = player.surface
  local mode = GR.ov_mode(player)
  local vert = mode == "world"
  local tucked = GR.ov_collapsed(player)
  local btn = GR.ov_dims(player, GR.ov_which(player))
  -- world view: the option box is its own element, made first so the column (made next)
  -- is drawn over it and hides the joint; the column never moves, whatever the box's width
  -- (map bar too: the box hangs under the bar, its top tucked under the bar's bottom edge)
  if not tucked then
    local act0 = GR.ov_active(st)
    if act0 == "traffic" or act0 == "producers" or act0 == "consumers" then
      local wing = player.gui.screen.add { type = "frame", name = GR.OV.WING_NAME, direction = "vertical",
        tags = { k = act0, mode = mode } }
      wing.style.padding = 2
      -- map bar: the traffic tools' box reaches the bar's right edge (measured in game)
      if act0 == "traffic" and not vert then wing.style.right_padding = 2 + GR.OV.BAR.RIGHT_PAD end
      if act0 == "traffic" then GR.ov_opts(wing, st, vert and "horizontal" or "vertical", player)
      else GR.ov_pmin(wing, player, act0, true) end
    end
  end
  local f = player.gui.screen.add { type = "frame", name = GR.OV.NAME, direction = "vertical", tags = { surface = surface.name, mode = mode, btn = btn },
    style = (not tucked) and "invisible_frame" or nil }
  f.style.padding = vert and { 2, 2, 2, 2 } or { 8, 2, 8, 2 }
  if not vert then
    f.style.width = GR.OV.W
    f.style.horizontal_align = "center"
  end
  local active = GR.ov_active(st)
  local pending = storage.ov_wait and storage.ov_wait[player.index]
  if GR.ov_collapsed(player) then
    -- tucked behind the minimap: a narrow tab to pull it back out, and a dot while an overlay is on
    f.tags = { surface = surface.name, mode = mode, collapsed = true, btn = btn }
    f.style.padding = { 4, 0, 4, 2 }
    local b = f.add { type = "button", caption = "◀", tags = { pp = "ov_collapse", v = false },
      tooltip = { "production-plus.ov-expand-tooltip" } }
    b.style.width = 18
    b.style.height = 2 * GR.OV.BTN
    b.style.padding = 0
    b.style.minimal_width = 0
    if active or pending then
      local dot = f.add { type = "label", caption = "[font=default-bold]●[/font]", tooltip = { "production-plus.ov-collapsed-active" } }
      dot.style.font_color = { 1, 0.8, 0.2 }
      dot.style.left_padding = 3
    end
    GR.ov_place(player, f)
    return
  end
  local traffic = active == "traffic"
  local power = active == "producers" or active == "consumers"
  -- only the buttons and the option boxes show: the panel itself has no background,
  -- the slots get their own frame (same size and place as the panel had)
  f.style.padding = 0
  if not vert then
    f.style.width = GR.OV.BAR.W
  end
  local column = vert and GR.ov_has_collapse(player)
  local slotbox
  if not vert then
    slotbox = f.add { type = "frame", direction = "vertical" }
    -- same 2 px padding as the world-view column, so both have the same border
    slotbox.style.padding = 2
    slotbox.style.width = GR.OV.BAR.W
    slotbox.style.horizontal_align = "center"
  end
  -- world view: [options] [column of slots], the options beside their slot
  local body = slotbox or f
  local inner   -- the column's own frame (world view)
  if vert then
    body = f.add { type = "flow", direction = "horizontal" }
    body.style.horizontal_spacing = 0
    -- the wing's frame starts level with the column's frame, one slot row per slot above
    local box = body.add { type = "frame", direction = "vertical" }
    box.style.padding = 2
    inner = box.add { type = "flow", direction = "vertical" }
    inner.style.vertical_spacing = 0
  end
  if column then
    -- collapse button above the column, right-aligned over the slots
    local top = inner.add { type = "flow", direction = "horizontal" }
    local push = top.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    local b = top.add { type = "button", caption = "▶", tags = { pp = "ov_collapse", v = true },
      tooltip = { "production-plus.ov-collapse-tooltip" } }
    b.style.width = GR.OV.BTN
    b.style.height = 20
    b.style.padding = 0
    b.style.minimal_width = 0
    b.style.font = "default-small"
  end
  -- dark inset behind the buttons, like the vanilla toggle grid: exactly 6 slots
  local holder = inner or body
  local ok, inset = pcall(holder.add, { type = "frame", style = "slot_button_deep_frame", direction = vert and "vertical" or "horizontal" })
  if not ok then inset = holder.add { type = "frame", style = "inside_deep_frame", direction = vert and "vertical" or "horizontal" } end
  inset.style.padding = 0
  inset.style.width = vert and GR.OV.BTN or GR.OV.SLOTS * GR.OV.BTN
  inset.style.height = vert and GR.OV.SLOTS * GR.OV.BTN or GR.OV.BTN
  local row = inset.add { type = "flow", direction = vert and "vertical" or "horizontal" }
  -- a flow only takes the spacing of its own direction
  if vert then row.style.vertical_spacing = 0 else row.style.horizontal_spacing = 0 end
  local rafts = GB.raft_world(surface)
  -- slot 1 is the page slot: ‹ › and the page; the other slots show that page's overlays
  local per, pages = GR.ov_pages()
  st.ov_page = math.max(1, math.min(pages, st.ov_page or 1))
  local pg = row.add { type = "flow", direction = "vertical" }
  pg.style.vertical_spacing = 0
  pg.style.width, pg.style.height = GR.OV.BTN, GR.OV.BTN
  local ab = pg.add { type = "flow", direction = "horizontal" }
  ab.style.horizontal_spacing = 0
  ab.style.width = GR.OV.BTN
  ab.style.horizontally_stretchable = true
  for _, d in ipairs({ -1, 1 }) do
    local b = ab.add { type = "button", caption = d < 0 and "‹" or "›", tags = { pp = "ov_page", d = d },
      tooltip = { d < 0 and ((st.ov_page == 1 or st.ov_exp) and "production-plus.ov-page-expand" or "production-plus.ov-page-prev")
        or (st.ov_exp and "production-plus.ov-page-collapse" or "production-plus.ov-page-next") } }
    -- the two halves share the slot's width
    b.style.horizontally_stretchable = true
    b.style.maximal_width = GR.OV.BTN
    b.style.height = GR.OV.BTN - 12
    b.style.padding = 0
    b.style.minimal_width = 0
    b.style.minimal_height = 0
    b.style.font = "default-large-bold"
    if d > 0 and st.ov_page >= pages and not st.ov_exp then b.enabled = false end
  end
  local pl = pg.add { type = "label", caption = st.ov_exp and "⊞" or (st.ov_page .. "/" .. pages), tooltip = { "production-plus.ov-page-tooltip" } }
  pl.style.font = "default-small"
  pl.style.width = GR.OV.BTN
  pl.style.horizontal_align = "center"
  pl.style.height = 12
  pl.style.top_padding = -3
  pl.style.font_color = CLR.LABEL
  for i, d in ipairs(GR.OV.KINDS) do
    if math.ceil(i / per) ~= st.ov_page then goto next_kind end
    local on = active == d.k or (pending and pending.k == d.k)
    local style = on and "yellow_slot_button" or "slot_button"
    local sprites, lk = d.sprites, d.k
    if d.k == "bases" and rafts then sprites, lk = GB.RAFT_SPRITES, "rafts" end
    local ok, b = pcall(row.add, { type = "sprite-button", style = style, sprite = pick_sprite(table.unpack(sprites)),
      tags = { pp = "ov", k = d.k }, tooltip = { "", { "production-plus.ov-" .. lk }, "\n", { "production-plus.ov-" .. lk .. "-tooltip" } } })
    if not ok then
      b = row.add { type = "sprite-button", style = "slot_button", sprite = pick_sprite(table.unpack(sprites)),
        tags = { pp = "ov", k = d.k }, tooltip = { "", { "production-plus.ov-" .. lk }, "\n", { "production-plus.ov-" .. lk .. "-tooltip" } } }
      if on then pcall(function() b.toggled = true end) end
    end
    b.style.size = GR.OV.BTN
    if d.k == "territory" then b.enabled = EV.has_territories(surface) end
    if away and d.k ~= "traffic" then
      b.enabled = false
      b.tooltip = { "", { "production-plus.ov-" .. d.k }, "\n", { "production-plus.ov-tr-off-map" } }
    end
    ::next_kind::
  end
  -- map bar: the slots sit centred in their frame; what hangs under them is placed by hand
  -- (the invisible panel doesn't centre its children)
  local slot0 = math.floor((GR.OV.W - GR.OV.SLOTS * GR.OV.BTN) / 2)

  if pending then
    local status = (slotbox or inner or f).add { type = "label", caption = { "production-plus.ov-scanning" } }
    status.style.font_color = CLR.LABEL
    if vert then status.style.maximal_width = (traffic and 4 or 1) * GR.OV.BTN; status.style.single_line = false end
  end
  if st.ov_exp then GR.ov_exp_build(player, st, surface, active, pending, away, vert) end
  GR.ov_place(player, f)
end

-- Overlays per page (slot 1 is the page slot) and how many pages.
function GR.ov_pages()
  local per = GR.OV.SLOTS - 1
  return per, math.max(1, math.ceil(#GR.OV.KINDS / per))
end

-- The slot an overlay's button is in on the current page (1 = the page slot when it's elsewhere).
function GR.ov_slot_of(st, k)
  local per = GR.ov_pages()
  for i, d in ipairs(GR.OV.KINDS) do
    if d.k == k then
      if math.ceil(i / per) == (st.ov_page or 1) then return 1 + (i - ((st.ov_page or 1) - 1) * per) end
      return 1
    end
  end
  return 1
end

-- ‹ › on the page slot: pages, and ‹ on page 1 opens every overlay at once (› closes it).
function GR.ov_page_click(player, st, d)
  local _, pages = GR.ov_pages()
  if st.ov_exp then
    if d > 0 then st.ov_exp, st.ov_page = nil, 1 end
  else
    local p = (st.ov_page or 1) + d
    if p < 1 then st.ov_exp, st.ov_page = true, 1
    else st.ov_page = math.min(pages, p) end
  end
  GR.ov_build(player)
end

-- Expanded: every overlay in a two-column grid, beside an area for the one that's on.
GR.OV.EXP_NAME = "pp_overlay_exp"
function GR.ov_exp_build(player, st, surface, active, pending, away, vert)
  local f = player.gui.screen.add { type = "frame", name = GR.OV.EXP_NAME, direction = "horizontal" }
  f.style.padding = 2
  local rafts = GB.raft_world(surface)
  -- map bar: rows as wide as the bar's slots under it, more rows going down
  local dir = vert and "horizontal" or "vertical"
  local ok, grid = pcall(f.add, { type = "frame", style = "slot_button_deep_frame", direction = dir })
  if not ok then grid = f.add { type = "frame", style = "inside_deep_frame", direction = dir } end
  grid.style.padding = 0
  -- columns as tall as the panel's slots, filled top to bottom; the first column sits next to
  -- the panel and more go further out (made right to left, since a flow lays out left to right)
  local rows = GR.OV.SLOTS
  local n = #GR.OV.KINDS
  local cols = math.max(1, math.ceil(n / rows))
  local colf = {}
  if vert then
    for c = cols, 1, -1 do
      local fl = grid.add { type = "flow", direction = "vertical" }
      fl.style.vertical_spacing = 0
      colf[c] = fl
    end
  else
    for c = 1, cols do
      local fl = grid.add { type = "flow", direction = "horizontal" }
      fl.style.horizontal_spacing = 0
      colf[c] = fl
    end
  end
  for i, d in ipairs(GR.OV.KINDS) do
    local col = colf[math.ceil(i / rows)]
    local on = active == d.k or (pending and pending.k == d.k)
    local sprites, lk = d.sprites, d.k
    if d.k == "bases" and rafts then sprites, lk = GB.RAFT_SPRITES, "rafts" end
    local ok2, b = pcall(col.add, { type = "sprite-button", style = on and "yellow_slot_button" or "slot_button", sprite = pick_sprite(table.unpack(sprites)),
      tags = { pp = "ov", k = d.k }, tooltip = { "", { "production-plus.ov-" .. lk }, "\n", { "production-plus.ov-" .. lk .. "-tooltip" } } })
    if not ok2 then
      b = col.add { type = "sprite-button", style = "slot_button", sprite = pick_sprite(table.unpack(sprites)), tags = { pp = "ov", k = d.k } }
    end
    b.style.size = GR.OV.BTN
    if d.k == "territory" then b.enabled = EV.has_territories(surface) end
    if away and d.k ~= "traffic" then b.enabled = false end
  end
end

-- Columns the expanded grid takes.
function GR.ov_exp_cols() return math.max(1, math.ceil(#GR.OV.KINDS / GR.OV.SLOTS)) end

-- The option boxes sit in a frame like the panel's, pulled under the panel's edge so the two
-- borders overlap and read as one frame. side: "right" (world view) or "top" (map bar).
GR.OV.OVERLAP = 4
GR.OV.WING_NAME = "pp_overlay_wing"
-- map bar: its height (8 + 40 + 8 padding, plus the frame's border) and how far an option
-- box's content sits in from its own edge (2 padding plus border); measured in game
GR.OV.BAR = { INSET = 6.3, TUCK = 6, RIGHT_PAD = 2.5 }
-- flush with the vanilla panel above: starts 2.5 px left of GR.OV.W's spot, 2.5 px wider (measured in game)
GR.OV.BAR.W = GR.OV.W + 2.5
GR.OV.BAR.H = GR.OV.BTN + 4 + 3                    -- 2 px padding plus the frame's border (measured)
GR.OV.BAR.SHIFT = -2.5
GR.OV.BAR.SLOT0 = (GR.OV.BAR.W - GR.OV.SLOTS * GR.OV.BTN) / 2   -- the buttons are centred in it
GR.OV.TUCK = 2    -- px the world-view option box reaches under the column (its border hides there; measured in game)
function GR.ov_wing(parent, side)
  local w = parent.add { type = "frame", direction = "vertical" }
  w.style.padding = 2
  pcall(function()
    if side == "right" then w.style.right_margin = -GR.OV.OVERLAP else w.style.top_margin = -GR.OV.OVERLAP end
  end)
  return w
end

-- Power producers / consumers: smallest group shown, typed in MW or stepped by 5.
GR.OV.PMIN_W = 210   -- width of that block, for placing the world-view column
function GR.ov_pmin(parent, player, what, side)
  local fr = parent.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  fr.style.padding = 4
  if side then fr.style.width = GR.OV.PMIN_W elseif side == false then fr.style.top_margin = 6 end
  local fields = {}
  for _, bound in ipairs({ "min", "max" }) do
    local row = fr.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 4
    local v = bound == "max" and PW.show_max(player, what) or PW.show_min(player, what)
    local tip = { "production-plus.power-" .. bound .. "-tooltip-" .. what }
    local l = row.add { type = "label", caption = { "production-plus.power-" .. bound }, tooltip = tip }
    l.style.width = 34
    local minus = row.add { type = "button", caption = "-", tags = { pp = "pmin_step", dir = -1, what = what, bound = bound },
      tooltip = { "production-plus.power-min-minus-tooltip" } }
    minus.style.width = 28
    minus.enabled = v > PW.SHOW.MIN
    local tf = row.add { type = "textfield", text = PW.bound_text(v, bound), numeric = true,
      allow_decimal = true, allow_negative = false, lose_focus_on_confirm = true,
      tags = { pp = "pmin_text", what = what, bound = bound }, tooltip = tip }
    tf.style.width = 64
    tf.style.horizontal_align = "right"
    fields[bound] = tf
    row.add { type = "label", caption = "MW", tooltip = tip }
    local plus = row.add { type = "button", caption = "+", tags = { pp = "pmin_step", dir = 1, what = what, bound = bound },
      tooltip = { "production-plus.power-min-plus-tooltip" } }
    plus.style.width = 28
    plus.enabled = v < PW.SHOW.MAX
  end
  return fields
end

-- The traffic options: stay in map view, show in world view, Belt walk tool, keep after
-- closing the map. While the overlay is kept on outside the map only the last one works.
GR.OV.TR_OPTS = 4
function GR.ov_opts(parent, st, dir, player)
  local away = player and LG.tr_away(player, st)
  local ok2, col = pcall(parent.add, { type = "frame", style = "slot_button_deep_frame", direction = dir })
  if not ok2 then col = parent.add { type = "frame", style = "inside_deep_frame", direction = dir } end
  col.style.padding = 0
  if dir == "vertical" then col.style.width = GR.OV.BTN else col.style.height = GR.OV.BTN end
  for _, o in ipairs({
    { k = "tr_lock", on = st.tr_lock, sprites = { "utility/map", "utility/questionmark" } },
    { k = "tr_world", on = st.tr_world, sprites = { "utility/search", "utility/search_icon", "utility/questionmark" } },
    { k = "tr_tool", on = false, sprites = { "item/pp-belt-walk-tool", "item/transport-belt", "utility/questionmark" } },
    { k = "tr_keep", on = st.tr_keep, sprites = { "utility/pin", "utility/track_button", "utility/questionmark" } },
  }) do
    local off = away and o.k ~= "tr_keep"
    local tip = off and { "", { "production-plus.ov-" .. o.k }, "\n", { "production-plus.ov-tr-off-map" } }
      or { "", { "production-plus.ov-" .. o.k }, "\n", { "production-plus.ov-" .. o.k .. "-tooltip" } }
    local okb, b = pcall(col.add, { type = "sprite-button", style = o.on and "yellow_slot_button" or "slot_button",
      sprite = pick_sprite(table.unpack(o.sprites)), tags = { pp = o.k }, tooltip = tip })
    if okb then
      b.style.size = GR.OV.BTN
      if off then b.enabled = false end
    end
  end
end

-- Cog setting: nudge the panel (all layouts) by a few pixels, before UI scale.
GR.OV.NUDGE = { STEP = 10, BIG = 50, FINE = 1, MAX_X = 400, MAX_Y = 600 }
-- Two offsets: "col" (the column beside the minimap and its collapsed tab), "bar" (map view bar).
-- "out": the column (and its tab) while the map is closed with the traffic overlay kept on.
GR.OV.OFFSET = { col = { "pp-ov-dx", "pp-ov-dy" }, bar = { "pp-ov-mx", "pp-ov-my" }, out = { "pp-ov-ox", "pp-ov-oy" },
  -- the option box, measured from where it sits against the panel
  wbar = { "pp-ov-wbx", "pp-ov-wby" }, wcol = { "pp-ov-wcx", "pp-ov-wcy" },
  -- the expanded slots (every overlay at once), measured from where they sit against the panel
  ebar = { "pp-ov-ebx", "pp-ov-eby" }, ecol = { "pp-ov-ecx", "pp-ov-ecy" } }

-- UI Tuning: slot button size per position (px before UI scale), and the map bar's extra width.
GR.OV.SIZE = { MIN = 20, MAX = 80, DEF = 40, STEP = 1, BIG = 5, KEY = { bar = "pp-ov-sz-bar", col = "pp-ov-sz-col", out = "pp-ov-sz-out" } }
GR.OV.BARW = { MIN = -100, MAX = 100, STEP = 1, BIG = 5 }
GR.OV.W0 = GR.OV.W   -- the bar's left edge stays where the 40 px bar's is

-- Which position the panel is in: "bar" (map bar), "col" (beside the minimap), "out" (map closed).
function GR.ov_which(player, tags)
  local side
  if tags then side = tags.collapsed or tags.mode == "world"
  else side = GR.ov_collapsed(player) or GR.ov_mode(player) == "world" end
  if not side then return "bar" end
  return player.controller_type == defines.controllers.remote and "col" or "out"
end

function GR.ov_size(player, which)
  local v = GR.OV.SIZE.DEF
  pcall(function() v = player.mod_settings[GR.OV.SIZE.KEY[which]].value end)
  return v or GR.OV.SIZE.DEF
end

function GR.ov_barw(player)
  local v = 0
  pcall(function() v = player.mod_settings["pp-ov-barw"].value end)
  return v or 0
end

-- Set the panel's measurements for one position (everything else is derived from them).
function GR.ov_dims(player, which)
  local b = GR.ov_size(player, which)
  local O = GR.OV
  O.BTN = b
  O.W = O.SLOTS * b + 14
  O.BAR.W = O.W + 2.5 + (which == "bar" and GR.ov_barw(player) or 0)
  O.BAR.H = b + 4 + 3
  O.BAR.SLOT0 = (O.BAR.W - O.SLOTS * b) / 2
  return b
end
function GR.ov_offset(player, which)
  local k = GR.OV.OFFSET[which or "col"]
  local dx, dy = 0, 0
  pcall(function() dx = player.mod_settings[k[1]].value end)
  pcall(function() dy = player.mod_settings[k[2]].value end)
  return dx or 0, dy or 0
end

function GR.ov_place(player, f)
  local which = GR.ov_which(player, f.tags)
  GR.ov_dims(player, which)
  GR.ov_place_base(player, f)
  local dx, dy = GR.ov_offset(player, which)
  local sc = player.display_scale or 1
  if dx ~= 0 or dy ~= 0 then
    local l = f.location
    local x, y = l.x or l[1], l.y or l[2]
    f.location = { x + math.floor(dx * sc), y + math.floor(dy * sc) }
  end
  GR.ov_place_exp(player, f)
  local wing = player.gui.screen[GR.OV.WING_NAME]
  if wing and wing.valid then
    local l = f.location
    local x, y = l.x or l[1], l.y or l[2]
    local k = wing.tags.k
    local slot = GR.ov_slot_of(get_state(player.index), k)
    if f.tags.mode == "world" then
      -- level with its slot, its right edge tucked under the column
      local top = (GR.ov_has_collapse(player) and 20 or 0) + (slot - 1) * GR.OV.BTN
      local w = (k == "traffic" and GR.OV.TR_OPTS * GR.OV.BTN or GR.OV.PMIN_W) + 4
      local wx, wy = GR.ov_offset(player, "wcol")
      local ex = player.gui.screen[GR.OV.EXP_NAME]
      local shift = (ex and ex.valid) and (GR.ov_exp_cols() * GR.OV.BTN + 6) or 0
      wing.location = { math.floor(x - (w + shift - GR.OV.TUCK - wx) * sc), math.floor(y + (top + wy) * sc) }
    else
      -- map bar: under the bar, its top tucked under the bar's bottom edge; the traffic
      -- tools line up with the traffic slot, the Min/Max box is centred
      local B = GR.OV.BAR
      local wx
      if k == "traffic" then
        wx = x + (B.SLOT0 + (slot - 1) * GR.OV.BTN - B.INSET) * sc
      else
        wx = x + (B.W - (GR.OV.PMIN_W + 2 * B.INSET)) / 2 * sc
      end
      local ox, oy = GR.ov_offset(player, "wbar")
      local ex = player.gui.screen[GR.OV.EXP_NAME]
      local down = (ex and ex.valid) and (GR.ov_exp_cols() * GR.OV.BTN + 6) or 0
      wing.location = { math.floor(wx + ox * sc), math.floor(y + (B.H - B.TUCK + down + oy) * sc) }
    end
  end
end

function GR.ov_place_exp(player, f)
  local ex = player.gui.screen[GR.OV.EXP_NAME]
  if not (ex and ex.valid) then return end
  local sc = player.display_scale or 1
  local l = f.location
  local x, y = l.x or l[1], l.y or l[2]
  local w = GR.ov_exp_cols() * GR.OV.BTN + 4 + 2
  if f.tags.mode == "world" then
    local ox, oy = GR.ov_offset(player, "ecol")
    ex.location = { math.floor(x - (w - 2 - ox) * sc), math.floor(y + ((GR.ov_has_collapse(player) and 20 or 0) + oy) * sc) }
  else
    -- map bar: under the bar, lined up with its slots (the option boxes hang under this)
    local B = GR.OV.BAR
    local ox, oy = GR.ov_offset(player, "ebar")
    ex.location = { math.floor(x + (B.SLOT0 - B.INSET - 2 + ox) * sc), math.floor(y + (B.H - B.TUCK + 6 + oy) * sc) }
  end
end

function GR.ov_place_base(player, f)
  GR.ov_place_base0(player, f)
  if (f.tags.collapsed or f.tags.mode == "world") and player.controller_type ~= defines.controllers.remote then
    local sc, O = player.display_scale or 1, GR.OV.MINI.OUT
    local l = f.location
    f.location = { (l.x or l[1]) + math.floor(O.DX * sc), (l.y or l[2]) + math.floor(O.DY * sc) }
  end
end

function GR.ov_place_base0(player, f)
  local sc = player.display_scale or 1
  local res = player.display_resolution
  if f.tags.collapsed then
    local M = GR.OV.MINI
    -- same edge and top as the expanded column (tab: 18 px button + 2 px padding)
    f.location = { math.floor(res.width - (M.RIGHT + M.W + M.GAP + 20) * sc), math.floor(M.TOP * sc) }
  elseif f.tags.mode == "world" then
    local M = GR.OV.MINI
    local act = GR.ov_active(get_state(player.index))
    local w = GR.OV.BTN + 4
    -- (the option box is a separate element: the column's place doesn't depend on it)
    f.location = { math.floor(res.width - (M.RIGHT + M.W + M.GAP + w) * sc), math.floor(M.TOP * sc) }
  else
    -- the bar hugs its buttons now: same buttons' place as the old, wider bar
    f.location = { math.floor(res.width - (GR.OV.W0 + GR.OV.RIGHT - GR.OV.BAR.SHIFT) * sc), math.floor(GR.OV.Y * sc) }
  end
end

-- UI Tuning section of the settings window: subgroups by where the setting shows.
function GR.ui_tuning(player, st, inner, LW, gscale_row)
  local shown = not GR.ov_hidden(player)
  local col_on = GR.ov_column(player)
  local N = GR.OV.NUDGE
  local box = inner.add { type = "flow", direction = "vertical" }
  box.style.left_padding = 8
  box.style.vertical_spacing = 4
  local function sub(key)
    local hd = box.add { type = "label", caption = { "production-plus.tun-" .. key }, tooltip = { "production-plus.tun-" .. key .. "-tooltip" } }
    hd.style.font = "default-bold"
    hd.style.top_margin = 4
    local t = box.add { type = "table", column_count = 2 }
    t.style.horizontal_spacing = 16
    t.style.vertical_spacing = 6
    t.style.left_padding = 8
    t.style.column_alignments[1] = "middle-left"
    t.style.column_alignments[2] = "middle-left"
    return t
  end
  local function label(t, key, w)
    local l = t.add { type = "label", caption = { "production-plus." .. key }, tooltip = { "production-plus." .. key .. "-tooltip" } }
    l.style.width = w or (LW - 8)
    return l
  end
  local function nudge(t, which, key, live)
    label(t, key)
    local orow = t.add { type = "flow", direction = "horizontal" }
    orow.style.vertical_align = "center"
    orow.style.horizontal_spacing = 2
    local dx, dy = GR.ov_offset(player, which)
    for _, a in ipairs({ { "◀", -1, 0 }, { "▲", 0, -1 }, { "▼", 0, 1 }, { "▶", 1, 0 } }) do
      local b = orow.add { type = "button", caption = a[1], tags = { pp = "ov_nudge", which = which, dx = a[2], dy = a[3] },
        tooltip = { "production-plus.ov-nudge-tooltip" } }
      b.style.width = 28
      b.style.minimal_width = 0
      b.style.padding = 0
      b.enabled = live and ((a[2] < 0 and dx > -N.MAX_X) or (a[2] > 0 and dx < N.MAX_X) or (a[3] < 0 and dy > -N.MAX_Y) or (a[3] > 0 and dy < N.MAX_Y))
    end
    local ol = orow.add { type = "label", caption = string.format("%d, %d", dx, dy), tooltip = { "production-plus." .. key .. "-tooltip" } }
    ol.style.width = 70
    ol.style.horizontal_align = "center"
    if not live then ol.style.font_color = CLR.LABEL end
    local rb = orow.add { type = "button", caption = { "production-plus.ov-offset-reset" }, tags = { pp = "ov_nudge", which = which, reset = true },
      tooltip = { "production-plus.ov-offset-reset-tooltip" } }
    rb.style.width = 60
    rb.style.minimal_width = 0
    rb.enabled = live and (dx ~= 0 or dy ~= 0)
  end
  local function stepper(t, key, value, text, tags_minus, tags_plus, can_minus, can_plus, live)
    label(t, key)
    local r = t.add { type = "flow", direction = "horizontal" }
    r.style.vertical_align = "center"
    r.style.horizontal_spacing = 4
    local minus = r.add { type = "button", caption = "-", tags = tags_minus, tooltip = { "production-plus.tun-step-tooltip" } }
    minus.style.width = 28
    minus.enabled = live and can_minus
    local l = r.add { type = "label", caption = text, tooltip = { "production-plus." .. key .. "-tooltip" } }
    l.style.width = 60
    l.style.horizontal_align = "center"
    if not live then l.style.font_color = CLR.LABEL end
    local plus = r.add { type = "button", caption = "+", tags = tags_plus, tooltip = { "production-plus.tun-step-tooltip" } }
    plus.style.width = 28
    plus.enabled = live and can_plus
  end
  local function size_row(t, which, live)
    local v = GR.ov_size(player, which)
    stepper(t, "tun-size", v, v .. " px", { pp = "ov_size", which = which, dir = -1 }, { pp = "ov_size", which = which, dir = 1 },
      v > GR.OV.SIZE.MIN, v < GR.OV.SIZE.MAX, live)
  end

  -- Loadouts: load a slot, or save the current values over one (asks when it isn't empty)
  do
    local cur = GR.tun_current(player, st.gscale_now or 100)
    local t = sub("loadouts")
    local ll = t.add { type = "label", caption = { "production-plus.tun-load" }, tooltip = { "production-plus.tun-load-tooltip" } }
    ll.style.width = LW - 8
    local r = t.add { type = "flow", direction = "horizontal" }
    r.style.vertical_align = "center"
    r.style.horizontal_spacing = 2
    for i = 1, GR.LOADOUTS do
      local lo = GR.tun_get(player, i)
      local on = lo and GR.tun_same(cur, lo)
      local b = r.add { type = "button", style = on and "yellow_slot_button" or "slot_button", caption = tostring(i), tags = { pp = "ui_load", i = i },
        tooltip = lo and { "", { "production-plus.tun-load-n", i }, "\n", GR.tun_desc(lo) } or { "production-plus.tun-load-empty", i } }
      b.style.size = 28
      b.style.padding = 0
      b.enabled = lo ~= nil
    end
    local sl = t.add { type = "label", caption = { "production-plus.tun-save" }, tooltip = { "production-plus.tun-save-tooltip" } }
    sl.style.width = LW - 8
    local r2 = t.add { type = "flow", direction = "horizontal" }
    r2.style.vertical_align = "center"
    r2.style.horizontal_spacing = 2
    if st.tun_save_ask then
      local q = r2.add { type = "label", caption = { "production-plus.tun-save-ask", st.tun_save_ask } }
      q.style.font = "default-bold"
      q.style.right_margin = 6
      local yes = r2.add { type = "button", style = "confirm_button", caption = { "production-plus.tun-save-yes" }, tags = { pp = "ui_save", i = st.tun_save_ask, sure = true } }
      yes.style.minimal_width = 0
      local no = r2.add { type = "button", caption = { "production-plus.tun-reset-no" }, tags = { pp = "ui_save_cancel" } }
      no.style.minimal_width = 0
    else
      for i = 1, GR.LOADOUTS do
        local b = r2.add { type = "button", style = "slot_button", caption = tostring(i), tags = { pp = "ui_save", i = i },
          tooltip = { "production-plus.tun-save-n", i } }
        b.style.size = 28
        b.style.padding = 0
      end
    end
  end
  -- Production window
  do
    local t = sub("window")
    gscale_row(t)
    local mw, mh = TG.max_pct(player)
    for _, d in ipairs({ { "w", "pp-win-w", TG.SIZE.MIN_W, mw }, { "h", "pp-win-h", TG.SIZE.MIN_H, mh } }) do
      local v = TG.pct(player, d[2])
      local r = t.add { type = "label", caption = { "production-plus.tun-win-" .. d[1] }, tooltip = { "production-plus.tun-win-" .. d[1] .. "-tooltip" } }
      r.style.width = LW - 8
      local row = t.add { type = "flow", direction = "horizontal" }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 4
      local minus = row.add { type = "button", caption = "-", tags = { pp = "win_size", k = d[1], dir = -1 }, tooltip = { "production-plus.tun-pct-tooltip" } }
      minus.style.width = 28
      minus.enabled = v > d[3]
      local l = row.add { type = "label", caption = v .. "%", tooltip = { "production-plus.tun-win-" .. d[1] .. "-tooltip" } }
      l.style.width = 60
      l.style.horizontal_align = "center"
      local plus = row.add { type = "button", caption = "+", tags = { pp = "win_size", k = d[1], dir = 1 }, tooltip = { "production-plus.tun-pct-tooltip" } }
      plus.style.width = 28
      plus.enabled = v < d[4]
    end
  end
  -- Overlay panel: map view (the bar; not shown while "Beside minimap" is on)
  local live_bar = shown and not col_on
  local t = sub("bar")
  size_row(t, "bar", live_bar)
  local bw = GR.ov_barw(player)
  stepper(t, "tun-barw", bw, string.format("%+d px", bw), { pp = "ov_barw", dir = -1 }, { pp = "ov_barw", dir = 1 },
    bw > GR.OV.BARW.MIN, bw < GR.OV.BARW.MAX, live_bar)
  nudge(t, "bar", "tun-panel-bar", live_bar)
  nudge(t, "wbar", "tun-box-bar", live_bar)
  nudge(t, "ebar", "tun-exp-bar", live_bar)
  -- Overlay panel: beside the minimap
  t = sub("col")
  size_row(t, "col", shown)
  nudge(t, "col", "tun-panel-col", shown)
  nudge(t, "wcol", "tun-box-col", shown)
  nudge(t, "ecol", "tun-exp-col", shown)
  -- Overlay panel: map closed (traffic kept on)
  t = sub("out")
  size_row(t, "out", shown)
  nudge(t, "out", "tun-panel-out", shown)

  local rr = box.add { type = "flow", direction = "horizontal" }
  rr.style.top_margin = 4
  local push = rr.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  if st.tun_confirm then
    -- second step: ask before wiping every tuning value
    local q = rr.add { type = "label", caption = { "production-plus.tun-reset-ask" } }
    q.style.font = "default-bold"
    q.style.right_margin = 6
    local yes = rr.add { type = "button", style = "red_button", caption = { "production-plus.tun-reset-yes" }, tags = { pp = "ui_reset_all", sure = true },
      tooltip = { "production-plus.tun-reset-all-tooltip" } }
    yes.style.minimal_width = 0
    local no = rr.add { type = "button", caption = { "production-plus.tun-reset-no" }, tags = { pp = "ui_reset_cancel" } }
    no.style.minimal_width = 0
  else
    local ra = rr.add { type = "button", caption = { "production-plus.tun-reset-all" }, tags = { pp = "ui_reset_all" },
      tooltip = { "production-plus.tun-reset-all-tooltip" } }
    ra.style.minimal_width = 0
  end
end

-- Every UI Tuning value back to its default.
GR.TUNING_INTS = { "pp-ov-dx", "pp-ov-dy", "pp-ov-mx", "pp-ov-my", "pp-ov-ox", "pp-ov-oy",
  "pp-ov-wbx", "pp-ov-wby", "pp-ov-wcx", "pp-ov-wcy", "pp-ov-barw", "pp-ov-ebx", "pp-ov-eby", "pp-ov-ecx", "pp-ov-ecy" }

-- Loadouts: 4 slots holding every UI Tuning value, kept in per-player settings.
GR.LOADOUTS = 4
GR.TUN_KEYS = { "pp-graph-scale", "pp-win-w", "pp-win-h", "pp-ov-sz-bar", "pp-ov-sz-col", "pp-ov-sz-out" }
for _, k in ipairs(GR.TUNING_INTS) do GR.TUN_KEYS[#GR.TUN_KEYS + 1] = k end

-- Current UI Tuning values (gscale: the graph scale as shown).
function GR.tun_current(player, gscale)
  local t = {}
  for _, k in ipairs(GR.TUN_KEYS) do
    local v = 0
    pcall(function() v = player.mod_settings[k].value end)
    t[k] = tonumber(v) or 0
  end
  t["pp-graph-scale"] = gscale
  return t
end

function GR.tun_ser(t)
  local parts = {}
  for _, k in ipairs(GR.TUN_KEYS) do parts[#parts + 1] = k .. "=" .. tostring(math.floor(t[k] or 0)) end
  return table.concat(parts, ";")
end

-- A saved loadout, or nil when the slot is empty.
function GR.tun_get(player, i)
  local raw = ""
  pcall(function() raw = player.mod_settings["pp-ui-load-" .. i].value end)
  if type(raw) ~= "string" or raw == "" then return nil end
  local t = {}
  for k, v in raw:gmatch("([%w%-]+)=(%-?%d+)") do t[k] = tonumber(v) end
  return next(t) and t or nil
end

function GR.tun_same(a, b)
  if not (a and b) then return false end
  for _, k in ipairs(GR.TUN_KEYS) do if (a[k] or 0) ~= (b[k] or 0) and b[k] ~= nil then return false end end
  return true
end

-- Tooltip text for a slot: what it holds.
function GR.tun_desc(t)
  local moved = 0
  for _, k in ipairs(GR.TUNING_INTS) do if k ~= "pp-ov-barw" and (t[k] or 0) ~= 0 then moved = moved + 1 end end
  return string.format("Window %d%% x %d%%\nGraph scale %d%%\nButton size: map bar %d, beside minimap %d, map closed %d px\nBar width %+d px\nOffsets moved: %d of 10",
    t["pp-win-w"] or TG.DEF["pp-win-w"], t["pp-win-h"] or TG.DEF["pp-win-h"], t["pp-graph-scale"] or GS.DEF, t["pp-ov-sz-bar"] or 40, t["pp-ov-sz-col"] or 40, t["pp-ov-sz-out"] or 40, t["pp-ov-barw"] or 0,
    math.floor(moved / 1 + 0.5))
end

function GR.ov_close(player)
  local f = player.gui.screen[GR.OV.NAME]
  if f and f.valid then f.destroy() end
  local ex = player.gui.screen[GR.OV.EXP_NAME]
  if ex and ex.valid then ex.destroy() end
  get_state(player.index).ov_exp = nil
  local w = player.gui.screen[GR.OV.WING_NAME]
  if w and w.valid then w.destroy() end
  if storage.ov_wait then storage.ov_wait[player.index] = nil end
end

function GR.ov_refresh(player)
  local f = player.gui.screen[GR.OV.NAME]
  if f and f.valid then GR.ov_build(player) end
end

-- Show / hide the panel with map view; keep it on the planet being viewed.
function GR.ov_tick(tick)
  if tick % GR.OV.MODE_EVERY ~= 0 then return end
  local full = tick % GR.OV.EVERY == 0
  for _, player in pairs(game.connected_players) do
    local f = player.gui.screen[GR.OV.NAME]
    if GR.ov_hidden(player) then
      -- no panel; an overlay opened from the window ends when you leave the map
      if f and f.valid then GR.ov_close(player) end
      if full and player.controller_type ~= defines.controllers.remote and not GR.ov_away(player) then
        local st = get_state(player.index)
        if GR.ov_active(st) then GR.ov_end(player, st) end
      end
    elseif not full then
      -- between the full checks: only follow map <-> world view, so the panel moves right away
      if f and f.valid and player.controller_type == defines.controllers.remote and f.tags.mode ~= GR.ov_mode(player) then
        GR.ov_build(player)
      end
    elseif player.controller_type == defines.controllers.remote or GR.ov_away(player) then
      -- (map closed with the traffic overlay kept on: the panel stays up beside the minimap)
      if not (f and f.valid) or f.tags.surface ~= player.surface.name or f.tags.mode ~= GR.ov_mode(player)
        or f.tags.btn ~= GR.ov_size(player, GR.ov_which(player, f.tags)) then GR.ov_build(player)
      else GR.ov_place(player, f) end
    elseif f and f.valid then
      GR.ov_close(player)
    end
  end
end

-- Pollution: every polluting building type's clusters at once.
function GR.ov_pollution_groups(data, surface)
  local groups = {}
  -- pollution per minute: the building type's emissions over the last minute (the game's own
  -- statistics), shared out by how much of that type is running in each group (modules included)
  local stats
  pcall(function() stats = surface and game.get_pollution_statistics(surface) end)
  for name, src in pairs(data.src or {}) do
    local proto = prototypes.entity[name]
    local rate = 0
    if stats then
      pcall(function()
        rate = stats.get_flow_count { name = name, category = "input", precision_index = defines.flow_precision_index.one_minute, count = true }
      end)
    end
    for _, cl in ipairs(PS.clusters(src)) do
      cl.label = proto and proto.localised_name or name
      cl.src = name
      cl.est = (src.run or 0) * cl.count / math.max(src.n or 1, 1)
      cl.pm = (src.wr or 0) > 0 and rate * (cl.wr or 0) / src.wr or 0
      groups[#groups + 1] = cl
    end
  end
  table.sort(groups, function(a, b)
    if a.pm ~= b.pm then return a.pm > b.pm end
    if a.est ~= b.est then return a.est > b.est end
    if a.count ~= b.count then return a.count > b.count end
    return a.x1 < b.x1
  end)
  return groups
end

-- Power: producers or consumers across every network on the planet.
function GR.ov_power_groups(player, st, pw, surface, what)
  local all = {}
  local names = power_state(st)
  local nets = {}
  for _, n in ipairs(pw.power.nets or {}) do
    local s = game.surfaces[n.surface]
    if s and s.name == surface.name and n.net and n.net.valid then
      local cls = find_clusters(player, n, what)
      if #cls > 0 then nets[#nets + 1] = net_label(player, names, n) end
      GR.power_label(n, cls, what)
      for _, cl in ipairs(cls) do all[#all + 1] = cl end
    end
  end
  local groups = GR.power_pick(player, st, all, what)
  groups.nets = #nets == 1 and nets[1] or (#nets > 1 and { "production-plus.ov-several-nets", #nets }) or nil
  return groups
end

-- Groups inside the Min / Max cut-offs for producers or consumers (what active groups draw
-- now, what idle ones could draw), active first. "Show all" lifts the cut-offs.
-- A group's identity across rescans: kind, planet, main building and rough position.
function PW.gkey(g, what)
  local cx, cy = math.floor((g.x1 + g.x2) / 64), math.floor((g.y1 + g.y2) / 64)
  return (what or g.what or "") .. "|" .. (g.surface or "") .. "|" .. (g.main or "") .. "|" .. cx .. "," .. cy
end

-- for_tab: the Power tab lists groups hidden from the map too (marked .off); the overlay leaves them out.
function GR.power_pick(player, st, all, what, for_tab)
  local off = st.pg_hide or {}
  local floor = PW.show_min(player, what) * 1e6
  local ceil = PW.show_max(player, what) * 1e6
  if ceil <= 0 then ceil = math.huge end
  local act, idle = {}, {}
  for _, g in ipairs(all) do
    if g.idle then idle[#idle + 1] = g else act[#act + 1] = g end
  end
  local function by(field)
    return function(a, b)
      if a[field] ~= b[field] then return a[field] > b[field] end
      if a.count ~= b.count then return a.count > b.count end
      return a.x1 < b.x1
    end
  end
  table.sort(act, by("pw_now"))
  table.sort(idle, by("pw_max"))
  local groups, hidden = {}, 0
  local showall = st.gr_all
  local function take(g, v)
    g.off = off[PW.gkey(g, what)] or nil
    if not (showall or (v >= floor and v <= ceil)) then hidden = hidden + 1
    elseif g.off and not for_tab and not showall then hidden = hidden + 1
    else groups[#groups + 1] = g end
  end
  for _, g in ipairs(act) do take(g, g.pw_now) end
  for _, g in ipairs(idle) do take(g, g.pw_max) end
  groups.hidden = hidden
  groups.total = #all
  return groups
end

function GR.power_label(n, clusters, what)
  for _, cl in ipairs(clusters) do
    local main, best = nil, -1
    for nm, w in pairs(cl.by or {}) do if w > best then main, best = nm, w end end
    local proto = main and prototypes.entity[main]
    cl.main = main
    cl.label = main and { "", "[entity=" .. main .. "] ", proto and proto.localised_name or main } or ""
    cl.net, cl.what, cl.surface = n.net, what, cl.surface or n.surface
  end
end

-- Power of one group (W): what it draws now, or for an idle group what it could draw.
function GR.power_of(g)
  if g.idle then return g.pw_max or 0 end
  return g.pw_now or 0
end

-- Open overlay k for the planet in view; scans first when there's nothing to show yet.
function GR.ov_open(player, st, k)
  local surface = player.surface
  if k == "traffic" then
    LG.tr_open(player, st, surface)
    return
  end
  if st.tr_map then LG.tr_finish(player, st) end
  if k == "territory" then
    EV.vul_open_overlay(player, st, surface)
    return
  end
  local wait
  if k == "bases" and GB.raft_world(surface) then return GB.ov_rafts(player, st, surface) end
  if k == "pollution" or k == "bases" then
    local data = PS.get(player.force, surface)
    if not data then
      local raw = {}
      pcall(function()
        for name, v in pairs(game.get_pollution_statistics(surface).input_counts) do
          if v > 0 and prototypes.entity[name] then raw[#raw + 1] = { name = name, p = v } end
        end
      end)
      wait = { k = k, surface = surface.name, pseudo = { surface = surface.name, raw_list = raw } }
    else
      local groups = k == "bases" and PT.bases(data) or GR.ov_pollution_groups(data, surface)
      GR.ov_show(player, st, k, surface, groups)
      return
    end
  else
    storage.ov_power = storage.ov_power or {}
    local pw = storage.ov_power[player.index]
    if pw and pw.surface == surface.name and pw.t and game.tick - pw.t < 3600 then
      GR.ov_show(player, st, k, surface, GR.ov_power_groups(player, st, pw, surface, k))
      return
    end
    pw = { surface = surface.name }
    storage.ov_power[player.index] = pw
    start_power_scan(player, pw)
    wait = { k = k, surface = surface.name, power = true }
  end
  storage.ov_wait = storage.ov_wait or {}
  storage.ov_wait[player.index] = wait
  GR.ov_refresh(player)
end

function GR.ov_show(player, st, k, surface, groups)
  if storage.ov_wait then storage.ov_wait[player.index] = nil end
  if #groups == 0 then
    player.print { "production-plus.ov-none", { "production-plus.ov-" .. k } }
    GR.ov_refresh(player)
    return
  end
  local spec = {
    pollution = { color = { 0.95, 0.45, 0.35 }, kind = "box" },
    bases = { color = { 0.75, 0.5, 1 }, kind = "base" },
    producers = { color = { 1, 0.6, 0.2 }, kind = "box" },
    consumers = { color = { 0.35, 0.65, 1 }, kind = "box" },
  }
  local sp = spec[k]
  local power = k == "producers" or k == "consumers"
  local title = { "production-plus.ov-title-" .. k }
  if power and groups.nets then title = { "production-plus.gr-title", title, groups.nets } end
  groups.nets = nil
  local hidden = groups.hidden
  groups.hidden, groups.total = nil, nil
  GR.start(player, st, {
    key = "ov|" .. k .. "|" .. surface.name, kind = sp.kind, ov = k, surface = surface.name, color = sp.color,
    title = title, label = { "production-plus.ov-" .. k }, groups = groups, power = power,
    hidden = power and hidden or nil, all = power and st.gr_all or nil,
  })
  GR.ov_refresh(player)
end

-- Runs pending overlay scans (only while someone is waiting for one).
function GR.ov_step()
  local w = storage.ov_wait
  if not (w and next(w)) then return end
  for index, job in pairs(w) do
    local player = game.get_player(index)
    local surface = game.surfaces[job.surface]
    if not (player and player.connected and surface and player.controller_type == defines.controllers.remote
      and player.surface.name == job.surface) then
      w[index] = nil
      if player then GR.ov_refresh(player) end
    else
      local st = get_state(index)
      if job.power then
        local pw = storage.ov_power[index]
        power_scan_step(pw); power_scan_step(pw)
        if not pw.power.scan then
          pw.t = game.tick
          GR.ov_show(player, st, job.k, surface, GR.ov_power_groups(player, st, pw, surface, job.k))
        end
      else
        PS.step(player, job.pseudo)
        local data = PS.get(player.force, surface)
        if data then
          GR.ov_show(player, st, job.k, surface, job.k == "bases" and PT.bases(data) or GR.ov_pollution_groups(data, surface))
        end
      end
    end
  end
end

function GR.ov_click(player, st, k)
  if GR.ov_active(st) == k then
    if k == "territory" then EV.vul_end(player, st)
    elseif k == "traffic" then LG.tr_finish(player, st)
    else GR.finish(player, st) end
    GR.ov_refresh(player)
    return
  end
  if storage.ov_wait and storage.ov_wait[player.index] then storage.ov_wait[player.index] = nil end
  GR.ov_open(player, st, k)
end

-- Window "show on map" buttons: open the matching overlay for the whole planet, with what
-- was clicked selected and centred; pressing again steps to the next group of that thing.
function GR.ov_from_window(player, st, k, surface, groups, match)
  local m = st.gr_map
  if m and m.ov == k and m.surface == surface.name then
    local n = #m.groups
    for step = 1, n do
      local i = (m.cur - 1 + step) % n + 1
      if match(m.groups[i]) then GR.pick(player, st, i, "fit") return end
    end
    return
  end
  local first
  for i, g in ipairs(groups) do if match(g) then first = i break end end
  if not first then return end
  GR.ov_show(player, st, k, surface, groups)
  if st.gr_map then GR.pick(player, st, first, "fit") end
end

-- Opening the window while an overlay is on: land on the matching tab.
function GR.land(player, st)
  local k = GR.ov_active(st)
  if not k then return end
  local m = st.gr_map or st.vul_map
  if m and m.surface and game.surfaces[m.surface] then st.surface = m.surface end
  if k == "bases" and st.gr_map and st.gr_map.raft then
    st.view, st.kind = "table", "evolution"
    local g = st.gr_map.groups[st.gr_map.cur]
    st.gb_raft = g and g.un or nil
    st.gb_esub = "rafts"
    st.en_sel = g and g.x and { g.x, g.y } or nil
  elseif k == "pollution" or k == "bases" then
    st.view, st.kind = "table", "pollution"
  elseif k == "producers" or k == "consumers" then
    st.view, st.kind = "table", "power"
    local g = st.gr_map and st.gr_map.groups[st.gr_map.cur]
    if g and g.net and g.net.valid then
      local ps = power_state(st)
      for _, n in ipairs(ps.nets) do
        if n.net and n.net.valid and n.net == g.net then ps.sel = n.key break end
      end
    end
  elseif k == "traffic" then
    st.view, st.kind = "table", "logistics"
  elseif k == "territory" then
    st.view, st.kind = "table", "evolution"
    local vm = st.vul_map
    local surface = game.surfaces[vm.surface]
    if vm.cur and surface then
      for _, ti in ipairs(EV.frontier(player, surface).list) do
        if (ti.cx .. "," .. ti.cy) == vm.cur then st.vul_sel = ti.idx break end
      end
    end
  end
end

---------------------------------------------------------------------------
-- Logistics tab: logistic networks, bot supply, charging, item flow,
-- starved requests and storage. History is recorded by the mod.
---------------------------------------------------------------------------
LG.SCALES = { "one_minute", "ten_minutes", "one_hour", "ten_hours", "fifty_hours", "two_hundred_fifty_hours", "one_thousand_hours" }
LG.KEEP = SAMPLES + SMOOTH + GROUP + 4
LG.BOTS_IDLE, LG.BOTS_OPEN = 4, 50       -- robots checked per tick (nobody looking / Logistics or traffic open)
LG.REC_OPEN, LG.REC_IDLE = 12, 120        -- ticks between network reads (the same two cases)
LG.CHARGE_EVERY, LG.CHARGE_IDLE = 60, 300   -- ticks between roboport queue reads (open / closed)
LG.TOP = 8                                 -- items kept per history sample
LG.FLOW_KEEP = 61                          -- minute buckets of trips kept (1 hour)
LG.SUBS = { "bots", "charging", "flow", "requests", "storage" }
LG.PALETTE = {
  { r = 0.56, g = 0.70, b = 0.85 }, { r = 0.88, g = 0.54, b = 0.29 }, { r = 0.59, g = 0.77, b = 0.35 },
  { r = 0.70, g = 0.62, b = 0.86 }, { r = 0.95, g = 0.80, b = 0.30 }, { r = 0.90, g = 0.40, b = 0.45 },
  { r = 0.35, g = 0.80, b = 0.75 }, { r = 0.85, g = 0.55, b = 0.80 },
}
LG.OTHER = { r = 0.6, g = 0.6, b = 0.6 }

function LG.data()
  storage.lg = storage.lg or {}
  local d = storage.lg
  d.rec, d.nets, d.names, d.anchor, d.bots, d.flow = d.rec or {}, d.nets or {}, d.names or {}, d.anchor or {}, d.bots or {}, d.flow or {}
  return d
end

function LG.key(surface_name, net) return surface_name .. "|" .. net.network_id end

-- Logistic networks of a force on a surface, without personal (mobile) ones.
-- Whether a network has a fixed roboport is cached for 10 s (net.cells builds every cell).
function LG.networks(force, surface, all)
  local out = {}
  if not all then
    local ok, list = pcall(function() return force.logistic_networks[surface.name] end)
    if not (ok and list) then return out end
    all = list
  end
  local d = LG.data()
  d.fixed = d.fixed or {}
  local now = game.tick
  for _, net in ipairs(all) do
    if net.valid then
      local key = LG.key(surface.name, net)
      local f = d.fixed[key]
      if not f or now - f.t > 600 then
        local fixed = false
        for _, c in ipairs(net.cells) do
          if c.valid and not c.mobile then fixed = true break end
        end
        f = { v = fixed, t = now }
        d.fixed[key] = f
      end
      if f.v then out[#out + 1] = net end
    end
  end
  return out
end

function LG.center(net)
  local x1, y1, x2, y2
  for i, c in ipairs(net.cells) do
    if i > 400 then break end
    local o = c.valid and c.owner
    if o and o.valid then
      local p = o.position
      if not x1 then x1, y1, x2, y2 = p.x, p.y, p.x, p.y
      else x1, y1, x2, y2 = math.min(x1, p.x), math.min(y1, p.y), math.max(x2, p.x), math.max(y2, p.y) end
    end
  end
  if not x1 then return 0, 0, { 0, 0, 0, 0 } end
  return (x1 + x2) / 2, (y1 + y2) / 2, { x1, y1, x2, y2 }
end

-- Name: by network id, else by any named roboport in it (survives merges and splits).
function LG.name(player, surface, net, key)
  local d = LG.data()
  local n = d.names[key]
  if n then return n end
  for i, c in ipairs(net.cells) do
    if i > 200 then break end
    local o = c.valid and c.owner
    local a = o and o.valid and o.unit_number and d.anchor[o.unit_number]
    if a then d.names[key] = a return a end
  end
  local cx, cy = LG.center(net)
  return net_place(player, { cx = cx, cy = cy, surface = surface.index })
end

function LG.rename(net, key, text)
  local d = LG.data()
  d.names[key] = text
  -- anchor the name on a few roboports so it survives one of them being removed;
  -- clearing the name clears it from every roboport of the network
  local placed = 0
  for i, c in ipairs(net.cells) do
    if i > 200 then break end
    local o = c.valid and not c.mobile and c.owner
    if o and o.valid and o.unit_number then
      if text then
        if placed < 5 then d.anchor[o.unit_number] = text; placed = placed + 1 end
      else
        d.anchor[o.unit_number] = nil
      end
    end
  end
end

function LG.charge(nd, net)
  local q, c, n = 0, 0, 0
  for _, cell in ipairs(net.cells) do
    if cell.valid and not cell.mobile then
      n = n + 1
      q = q + (cell.to_charge_robot_count or 0)
      c = c + (cell.charging_robot_count or 0)
    end
  end
  nd.q, nd.c, nd.ports = q, c, n
end

-- Every 12 ticks: bots and charging per network, into history rings for each time scale.
function LG.record(tick)
  local watched = storage.lg_watch and next(storage.lg_watch)
  local every = watched and LG.REC_OPEN or LG.REC_IDLE
  if tick % every ~= 0 then return end
  local d = LG.data()
  for _, force in pairs(game.forces) do
    if #(force.players or {}) > 0 then
      -- read once: every read builds the whole table of networks on every surface
      for sname, list in pairs(force.logistic_networks or {}) do
        local surface = game.surfaces[sname]
        if surface then
          for _, net in ipairs(LG.networks(force, surface, list)) do
            local key = LG.key(sname, net)
            local nd = d.nets[key]
            if not nd then nd = { acc = {}, net = net }; d.nets[key] = nd end
            nd.net, nd.seen, nd.force = net, tick, force.name
            if not nd.ct or tick - nd.ct >= (watched and LG.CHARGE_EVERY or LG.CHARGE_IDLE) then GB.prof("  logistics charge", LG.charge, nd, net); nd.ct = tick end
            local total = net.all_logistic_robots or 0
            local busy = total - (net.available_logistic_robots or 0)
            local rec = d.rec[key]
            if not rec then rec = {}; d.rec[key] = rec end
            for _, sk in ipairs(LG.SCALES) do
              local t = TICKS_PER_SAMPLE[sk]
              if tick % t == 0 then
                local ring = rec[sk]
                if not ring then ring = {}; rec[sk] = ring end
                local n = tick / t
                local acc = nd.acc[sk] or {}
                local items, list = {}, {}
                for nm, v in pairs(acc) do list[#list + 1] = { nm, v } end
                table.sort(list, function(a, b) return a[2] > b[2] end)
                for i = 1, math.min(LG.TOP, #list) do items[list[i][1]] = list[i][2] end
                local v = { busy, total, nd.q or 0, items }
                ring[n] = v
                ring[n - LG.KEEP] = nil
                -- read less often than this scale samples: the samples in between get the same
                -- value (the graph stays a line, no gaps)
                for g = 1, every / t - 1 do
                  if ring[n - g] == nil then ring[n - g] = v end
                end
                nd.acc[sk] = {}
              end
            end
          end
        end
      end
    end
  end
  -- forget networks gone for an hour
  if tick % 3600 == 0 then
    for key, nd in pairs(d.nets) do
      if tick - (nd.seen or 0) > 216000 then d.nets[key], d.rec[key], d.flow[key], d.names[key] = nil, nil, nil, nil end
    end
    if d.fixed then
      for key, f in pairs(d.fixed) do if tick - f.t > 3600 then d.fixed[key] = nil end end
    end
    for un, b in pairs(d.bots) do
      if tick - (b.t or 0) > 36000 then d.bots[un] = nil end
    end
    if tick % 216000 == 0 then LG.prune(d, tick) end
  end
end

-- Hourly: drop saved data nothing will read again (gone chests, networks, roboports).
function LG.prune(d, tick)
  d.area_names = nil
  for key, c in pairs(d.cl or {}) do
    if not d.nets[key] or tick - (c.t or 0) > 36000 then d.cl[key] = nil end
  end
  for key, c in pairs(d.sub or {}) do
    if not d.nets[key] or tick - (c.t or 0) > 3600 then d.sub[key] = nil end
  end
  for un, r in pairs(storage.lg_trace or {}) do
    if tick - (r.t or 0) > LG.CL.TRACE_TTL then storage.lg_trace[un] = nil end
  end
  for un, t in pairs(storage.lg_tq_set or {}) do
    if tick - t > 600 then storage.lg_tq_set[un] = nil end
  end
  local q = storage.lg_tq
  if q then
    local keep = {}
    for _, job in ipairs(q) do if job.e and job.e.valid then keep[#keep + 1] = job end end
    storage.lg_tq = keep
  end
  if game.get_entity_by_unit_number then
    for un in pairs(d.anchor) do
      local ok, e = pcall(game.get_entity_by_unit_number, un)
      if ok and not (e and e.valid) then d.anchor[un] = nil end
    end
  end
end

-- A delivery finished: count it for the graphs and the flow buckets.
function LG.finish(d, b, tick)
  if not (b.dst and b.item) then return end
  local nd = d.nets[b.k]
  if not nd then return end
  local n = b.n or 1
  for _, sk in ipairs(LG.SCALES) do
    local acc = nd.acc[sk] or {}
    nd.acc[sk] = acc
    acc[b.item] = (acc[b.item] or 0) + n
  end
  local fl = d.flow[b.k]
  if not fl then fl = { t0 = tick }; d.flow[b.k] = fl end
  local m = math.floor(tick / 3600)
  local bucket = fl[m]
  if not bucket then
    bucket = {}
    -- drop every bucket older than the hour kept (there can be gaps with no deliveries)
    for k in pairs(fl) do if type(k) == "number" and k <= m - LG.FLOW_KEEP then fl[k] = nil end end
    fl[m] = bucket
  end
  local rk = tostring(b.src or 0) .. ">" .. b.dst .. ">" .. b.item
  local e = bucket[rk]
  if not e then
    e = { n = 0, c = 0, item = b.item, src = b.src, dst = b.dst, sp = b.sp, dp = b.dp }
    bucket[rk] = e
  end
  e.n = e.n + n
  e.c = (e.c or 0) + 1
end

function LG.item_of(order, robot)
  local ti = order.target_item
  if type(ti) == "table" then return ti.name and (type(ti.name) == "string" and ti.name or ti.name.name) end
  if type(ti) == "string" then return ti end
  local ok, inv = pcall(function() return robot.get_inventory(defines.inventory.robot_cargo) end)
  if ok and inv and inv.valid and not inv.is_empty() then return inv[1].name end
end

-- Watch logistic robots round-robin: pickup = where from, deliver = where to; when the
-- delivery order is gone, the trip is done.
function LG.bot_step(tick, budget)
  local d = LG.data()
  local keys = d.rr_keys
  if not keys or #keys == 0 or (d.rr_i or 1) > #keys then
    -- a full pass is done: a bot not seen in it has docked (or died) since; its delivery is over
    if d.rr_t0 then
      for un, b in pairs(d.bots) do
        if (b.t or 0) < d.rr_t0 then
          if b.dst then LG.finish(d, b, tick) end
          d.bots[un] = nil
        end
      end
    end
    d.rr_t0 = tick
    keys = {}
    for key, nd in pairs(d.nets) do if nd.net and nd.net.valid then keys[#keys + 1] = key end end
    table.sort(keys)
    d.rr_keys, d.rr_i = keys, 1
    if #keys == 0 then return end
  end
  local ROT = defines.robot_order_type
  while budget > 0 and d.rr_i <= #keys do
    local key = keys[d.rr_i]
    local nd = d.nets[key]
    local net = nd and nd.net
    if not (net and net.valid) then
      d.rr_i = d.rr_i + 1
    else
      if not nd.robots or (nd.rp or 1) > #nd.robots then
        local ok, list = GB.prof("  robot list read", pcall, function() return net.logistic_robots end)
        nd.robots, nd.rp = ok and list or {}, 1
        if #nd.robots == 0 then d.rr_i = d.rr_i + 1; nd.robots = nil end
      end
      local list = nd.robots
      if list then
        local stop = math.min(#list, nd.rp + budget - 1)
        for i = nd.rp, stop do
          local r = list[i]
          if r.valid then
            if not nd.speed_t or tick - nd.speed_t > 3600 then
              nd.speed_t = tick
              pcall(function() nd.speed = r.prototype.speed * (1 + (r.force.worker_robots_speed_modifier or 0)) * 60 end)
            end
            local un = r.unit_number
            local b = d.bots[un]
            local q = r.robot_order_queue
            local o = q and q[1]
            if o and o.type == ROT.pickup and o.target and o.target.valid then
              local tu = o.target.unit_number
              if b and b.dst then LG.finish(d, b, tick); b = nil end
              if not b or b.src ~= tu then
                b = { k = key, src = tu, sp = o.target.position }
                d.bots[un] = b
              end
              b.t = tick
            elseif o and o.type == ROT.deliver and o.target and o.target.valid then
              local tu = o.target.unit_number
              if b and b.dst and b.dst ~= tu then LG.finish(d, b, tick); b = nil end
              if not b then b = { k = key }; d.bots[un] = b end
              if not b.dst then
                b.dst, b.dp = tu, o.target.position
                b.item = LG.item_of(o, r)
                b.n = o.target_count or 1
              end
              b.t = tick
            elseif b then
              if b.dst then LG.finish(d, b, tick) end
              d.bots[un] = nil
            end
          end
        end
        budget = budget - (stop - nd.rp + 1)
        nd.rp = stop + 1
        if nd.rp > #list then d.rr_i = d.rr_i + 1; nd.robots = nil end
      end
    end
  end
end

function LG.tick(tick)
  GB.prof("  logistics record", LG.record, tick)
  local busy = storage.lg_watch and next(storage.lg_watch)
  LG.bot_step(tick, busy and LG.BOTS_OPEN or LG.BOTS_IDLE)
  -- provider traces only while someone looks at the tab or the overlay
  if busy and tick % 10 == 0 then LG.trace_step(storage.lg_limit or LG.BELT.DEFAULT) end
end

-- Graph scale: 5s shows the 1m history (the mod samples every 12 ticks).
function LG.gkey(st)
  if st.scale == "five_seconds" then return "one_minute" end
  return st.scale == "all" and "one_thousand_hours" or st.scale
end

-- Trips in the time window of the tab's scale (minute buckets, at most the last hour).
function LG.window(st)
  local s = st.scale
  if s == "five_seconds" or s == "one_minute" then return 1 end
  if s == "ten_minutes" then return 10 end
  return 60
end

function LG.trips(key, minutes)
  local fl = LG.data().flow[key]
  local out = {}
  if not fl then return out, minutes end
  local now = math.floor(game.tick / 3600)
  local frac = (game.tick % 3600) / 3600
  for m = now - minutes, now do
    local bucket = fl[m]
    if bucket then
      for rk, e in pairs(bucket) do
        local o = out[rk]
        if not o then o = { n = 0, c = 0, item = e.item, src = e.src, dst = e.dst, sp = e.sp, dp = e.dp }; out[rk] = o end
        o.n = o.n + e.n
        o.c = o.c + (e.c or 1)
      end
    end
  end
  -- the loop reads `minutes` full buckets plus the current partial one; never more
  -- time than trips have been counted for this network
  local covered = minutes + frac
  if fl.t0 then covered = math.min(covered, (game.tick - fl.t0) / 3600) end
  return out, math.max(covered, 1 / 6)
end

-- Routes: area -> area per item, biggest first.
function LG.routes(trips, area_of, minutes)
  local r = {}
  for _, e in pairs(trips) do
    local sa, da = e.src and area_of[e.src], area_of[e.dst]
    if sa and da and sa ~= da then
      local k = tostring(sa.anchor) .. ">" .. tostring(da.anchor) .. ">" .. e.item
      local x = r[k]
      if not x then x = { from = sa, to = da, item = e.item, n = 0, trips = {} }; r[k] = x end
      x.n = x.n + e.n
      x.trips[#x.trips + 1] = e
    end
  end
  local list = {}
  for _, x in pairs(r) do x.rate = x.n / minutes; list[#list + 1] = x end
  table.sort(list, function(a, b) return a.rate > b.rate end)
  return list
end

-- Colours: the top items each get one, the rest share grey.
function LG.colors(list_of_items)
  local c = {}
  for i, nm in ipairs(list_of_items) do c[nm] = LG.PALETTE[i] or LG.OTHER end
  return c
end

---------------------------------------------------------------------------
-- Clusters: requesters grouped by what they ask for, providers by the machines
-- that feed them (traced back over inserters, loaders and belts), so a block shows
-- up even when bots never deliver to it.
---------------------------------------------------------------------------
LG.CL = { LINK = 16, NEAR = 3, PAD = 0.5, EVERY = 300, TRACE_TTL = 18000, TRACES_PER_STEP = 4 }

-- Belt walk length (belt pieces followed upstream per provider), a per-player setting.
LG.BELT = { MIN = 50, MAX = 5000, STEP = 50, DEFAULT = 300 }
function LG.belt_limit(player)
  local v
  pcall(function() v = player.mod_settings["pp-belt-walk"].value end)
  if type(v) ~= "number" then v = LG.BELT.DEFAULT end
  return math.max(LG.BELT.MIN, math.min(LG.BELT.MAX, v))
end

function LG.qname(n) return type(n) == "string" and n or (type(n) == "table" and (n.name or n[1])) or nil end

function LG.is_machine(e) return e and e.valid and (e.type == "assembling-machine" or e.type == "furnace") end
LG.CHEST_TYPES = { container = true, ["logistic-container"] = true, ["linked-container"] = true, ["infinity-container"] = true }
LG.CHESTS_MAX = 50   -- chests a provider trace goes through on its way to the machines
LG.CHEST_DEPTH = 2   -- how many chests deep past the provider a trace may go
LG.ITEM_READS = 300  -- belts near the provider read for the item filter
LG.BELT_TYPES = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, ["linked-belt"] = true,
  loader = true, ["loader-1x1"] = true, ["lane-splitter"] = true }

-- What a machine makes (recipe products per minute), or nil.
function LG.machine_out(e)
  local out
  pcall(function()
    local recipe = e.get_recipe()
    if not recipe and e.type == "furnace" then
      local pr = e.previous_recipe
      local name = pr and LG.qname(pr.name)
      recipe = name and prototypes.recipe[name]
    end
    if not recipe then return end
    local info = CAP.products(recipe)
    local per_min = (e.crafting_speed or 1) * (1 + (e.productivity_bonus or 0)) * 60 / info.energy
    out = { recipe = recipe.name, list = {} }
    for _, pr in ipairs(info.list) do
      if pr.kind == "items" then out.list[#out.list + 1] = { name = pr.name, rate = per_min * pr.amount } end
    end
  end)
  return out
end

---------------------------------------------------------------------------
-- Belt walk tool (0.3.4): marked belts are walked by provider traces without counting
-- toward the belt walk length. Marks are per surface, keyed by belt unit number.
---------------------------------------------------------------------------
LG.BW = { TYPES = { "transport-belt", "underground-belt", "splitter", "linked-belt", "loader", "loader-1x1" },
  TOOL = "pp-belt-walk-tool", CAP = 20000, EDGES = 4000, W = 12, COLOR = { r = 0.2, g = 0.85, b = 1 }, LINES_TTL = 3600 }

-- Joins consecutive straight segments ({x1, y1, x2, y2}, upstream to downstream) into longer lines.
function LG.merge_lines(edges)
  local function key(x, y) return string.format("%.1f,%.1f", x, y) end
  local out, inn = {}, {}
  for i, e in ipairs(edges) do
    local a, b = key(e[1], e[2]), key(e[3], e[4])
    out[a] = out[a] or {}; out[a][#out[a] + 1] = i
    inn[b] = inn[b] or {}; inn[b][#inn[b] + 1] = i
  end
  local function dir(e)
    local dx, dy = e[3] - e[1], e[4] - e[2]
    local l = math.sqrt(dx * dx + dy * dy)
    if l < 1e-6 then return 0, 0 end
    return dx / l, dy / l
  end
  local function straight(e1, e2)
    local ax, ay = dir(e1)
    local bx, by = dir(e2)
    return math.abs(ax - bx) < 1e-3 and math.abs(ay - by) < 1e-3
  end
  -- the single straight edge that continues e at its end (or nil)
  local function nxt(e)
    local k = key(e[3], e[4])
    local o, i = out[k], inn[k]
    if o and #o == 1 and i and #i == 1 and straight(e, edges[o[1]]) then return o[1] end
  end
  local function prv(e)
    local k = key(e[1], e[2])
    local o, i = out[k], inn[k]
    if o and #o == 1 and i and #i == 1 and straight(edges[i[1]], e) then return i[1] end
  end
  local used, lines = {}, {}
  for i0 in ipairs(edges) do
    if not used[i0] then
      local h, guard = i0, 0
      while guard < #edges do
        local p = prv(edges[h])
        if not p or used[p] or p == i0 then break end
        h, guard = p, guard + 1
      end
      local e = edges[h]
      used[h] = true
      local x1, y1, x2, y2 = e[1], e[2], e[3], e[4]
      local c = h
      while true do
        local nx = nxt(edges[c])
        if not nx or used[nx] then break end
        used[nx] = true
        c = nx
        x2, y2 = edges[c][3], edges[c][4]
      end
      lines[#lines + 1] = { x1, y1, x2, y2 }
    end
  end
  return lines
end

-- The other end of an underground belt or a linked belt (either end), as a list.
function LG.bw_pair(b)
  local list = {}
  if b.type == "underground-belt" then
    pcall(function()
      local nb = b.neighbours
      if type(nb) == "table" and not nb.valid then
        for _, x in ipairs(nb) do if x and x.valid then list[#list + 1] = x end end
      elseif nb and nb.valid then list[#list + 1] = nb end
    end)
    if #list == 0 then pcall(function() local x = LG.bw_scan(b); if x then list[1] = x end end) end
  elseif b.type == "linked-belt" then
    pcall(function() local nb = b.linked_belt_neighbour; if nb and nb.valid then list[#list + 1] = nb end end)
  end
  return list
end

-- Fallback partner lookup: walk along the underground's axis (ahead for an entrance,
-- behind for an exit) up to its max distance for the first same-name underground facing
-- the same way; it pairs if it is the other kind.
LG.BW_DIRS = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
function LG.bw_scan(b)
  local v = LG.BW_DIRS[b.direction]
  if not v then return nil end
  local kind = b.belt_to_ground_type
  local sgn = (kind == "input") and 1 or -1
  local max = 10
  pcall(function() max = b.prototype.max_underground_distance or max end)
  local p, opp = b.position, (b.direction + 8) % 16
  for _, sg in ipairs({ sgn, -sgn }) do
    for i = 1, max + 1 do
      local at = { p.x + v[1] * sg * i, p.y + v[2] * sg * i }
      local hit = false
      for _, e in ipairs(b.surface.find_entities_filtered{ position = at, type = "underground-belt", name = b.name }) do
        if e.valid and (e.direction == b.direction or e.direction == opp) then
          if e.belt_to_ground_type ~= kind then return e end
          hit = true
        end
      end
      if hit then break end
    end
  end
  return nil
end

-- Loose ends of a set of lines ({ x1, y1, x2, y2 }): points only one line touches. The walk
-- lanes get a port dot there instead of a square line end.
LG.BW.PORT = 0.6
function LG.line_ends(lines)
  local n, at = {}, {}
  for _, l in ipairs(lines) do
    for _, p in ipairs({ { l[1], l[2] }, { l[3], l[4] } }) do
      local k = string.format("%.2f,%.2f", p[1], p[2])
      n[k] = (n[k] or 0) + 1
      at[k] = p
    end
  end
  local out = {}
  for k, c in pairs(n) do if c == 1 then out[#out + 1] = at[k] end end
  return out
end

-- Every belt piece next to b along the belt (both ways, through undergrounds and links).
-- Scripted belt balancers (Belt Balancer 2/3, Better Belt Balancer and the like): a group of
-- touching "part" blocks that moves items from the belts pointing into it to the belts leading
-- out. The game doesn't link those belts, so traces and the Belt walk tool bridge the group.
LG.BAL = { NAMES = { ["balancer-part"] = true, ["bbb-balancer-part"] = true, ["bbb-lane-balancer-part"] = true }, MAX = 200 }
function LG.is_bal(e)
  if not (e and e.valid) then return false end
  if LG.BAL.NAMES[e.name] then return true end
  return e.type == "simple-entity-with-force" and e.name:find("balancer", 1, true) ~= nil
end

function LG.bal_key(x, y) return string.format("%d,%d", math.floor(x), math.floor(y)) end

-- Tiles a belt piece hands items to (out) or takes them from (inp), for touching a balancer.
function LG.bal_tiles(e, out)
  local v = LG.BW_DIRS[e.direction]
  if not v then return {} end
  local p, sg = e.position, out and 1 or -1
  local t = e.type
  if t == "splitter" or t == "lane-splitter" then
    local px, py = -v[2], v[1]
    local r = {}
    for _, k in ipairs({ -0.5, 0.5 }) do r[#r + 1] = { p.x + v[1] * sg + px * k, p.y + v[2] * sg + py * k } end
    return r
  elseif t == "underground-belt" then
    -- an entrance only takes in, an exit only gives out
    local kind = e.belt_to_ground_type
    if (out and kind == "input") or (not out and kind == "output") then return {} end
  elseif t == "loader" or t == "loader-1x1" then
    local kind = e.loader_type
    if (out and kind == "input") or (not out and kind == "output") then return {} end
    local d = t == "loader" and 1.5 or 1
    return { { p.x + v[1] * sg * d, p.y + v[2] * sg * d } }
  elseif t == "linked-belt" then
    return {}
  end
  return { { p.x + v[1] * sg, p.y + v[2] * sg } }
end

-- The balancer part on a tile, if any.
function LG.bal_at(surface, x, y)
  local found
  pcall(function()
    for _, e in ipairs(surface.find_entities_filtered { position = { math.floor(x) + 0.5, math.floor(y) + 0.5 }, type = "simple-entity-with-force" }) do
      if LG.is_bal(e) then found = e break end
    end
  end)
  return found
end

-- Every touching part of the balancer that part belongs to: { set = tile keys, center, box }.
function LG.bal_group(part)
  local surface = part.surface
  local p0 = part.position
  local set, list, head = { [LG.bal_key(p0.x, p0.y)] = true }, { p0 }, 1
  local x1, y1, x2, y2 = p0.x, p0.y, p0.x, p0.y
  while head <= #list and #list < LG.BAL.MAX do
    local p = list[head]
    head = head + 1
    for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local x, y = p.x + d[1], p.y + d[2]
      local k = LG.bal_key(x, y)
      if not set[k] then
        local e = LG.bal_at(surface, x, y)
        if e then
          set[k] = true
          list[#list + 1] = e.position
          x1, y1, x2, y2 = math.min(x1, x), math.min(y1, y), math.max(x2, x), math.max(y2, y)
        end
      end
    end
  end
  return { set = set, center = { (x1 + x2) / 2, (y1 + y2) / 2 }, box = { x1, y1, x2, y2 }, surface = surface }
end

-- Belt pieces around a balancer group that feed it (up) or that it feeds (not up).
function LG.bal_ends(g, up)
  local out = {}
  local b = g.box
  local ok, near = pcall(function()
    return g.surface.find_entities_filtered { area = { { b[1] - 2.5, b[2] - 2.5 }, { b[3] + 2.5, b[4] + 2.5 } }, type = LG.BW.TYPES }
  end)
  for _, e in ipairs(ok and near or {}) do
    if e.valid and not LG.bw_hidden(e) then
      for _, t in ipairs(LG.bal_tiles(e, up)) do
        if g.set[LG.bal_key(t[1], t[2])] then out[#out + 1] = e break end
      end
    end
  end
  return out
end

-- Across balancers from belt piece b: the pieces feeding the balancer it takes from (up), or
-- also the pieces fed by the balancer it hands to. Returns the pieces and the groups' centres.
function LG.bal_links(b, up_only)
  local list, centers, seen = {}, {}, {}
  -- only where a side is open: a belt fed (or feeding) a balancer has no belt there
  -- (a mod's hidden belts hooked on don't count: Better Belt Balancer links its own)
  local function real(n)
    if LG.bw_hidden(n) then return false end
    local q = n.position
    return not LG.bal_at(n.surface, q.x, q.y)   -- a belt sitting inside a balancer is its internals
  end
  local nin, nout = 0, 0
  pcall(function() for _, n in ipairs(b.belt_neighbours.inputs or {}) do if real(n) then nin = nin + 1 end end end)
  pcall(function() for _, n in ipairs(b.belt_neighbours.outputs or {}) do if real(n) then nout = nout + 1 end end end)
  local wide = b.type == "splitter" or b.type == "lane-splitter"
  local check_up, check_down = nin < (wide and 2 or 1), (not up_only) and nout < (wide and 2 or 1)
  if b.type == "underground-belt" then
    if b.belt_to_ground_type == "output" then check_up = false else check_down = false end
  end
  if not (check_up or check_down) then return list, centers end
  local function via(tiles, up)
    for _, t in ipairs(tiles) do
      local part = LG.bal_at(b.surface, t[1], t[2])
      if part and part.unit_number and not seen[part.unit_number] then
        local g = LG.bal_group(part)
        seen[part.unit_number] = true
        centers[#centers + 1] = g.center
        for _, e in ipairs(LG.bal_ends(g, up)) do if e ~= b then list[#list + 1] = e end end
      end
    end
  end
  if check_up then pcall(function() via(LG.bal_tiles(b, false), true) end) end
  if check_down then pcall(function() via(LG.bal_tiles(b, true), false) end) end
  return list, centers
end

-- Belt pieces a mod hides (e.g. a balancer's own internal belts): never walked or drawn.
function LG.bw_hidden(e)
  local h = false
  pcall(function() h = e.prototype.hidden == true end)
  if not h and e.type == "linked-belt" then
    -- a linked belt inside a balancer is the balancer's own plumbing
    pcall(function() local q = e.position; h = LG.bal_at(e.surface, q.x, q.y) ~= nil end)
  end
  return h
end

function LG.bw_next(b, up_only)
  local list = {}
  pcall(function() for _, n in ipairs(b.belt_neighbours.inputs or {}) do list[#list + 1] = n end end)
  if not up_only then
    pcall(function() for _, n in ipairs(b.belt_neighbours.outputs or {}) do list[#list + 1] = n end end)
  end
  for _, n in ipairs(LG.bw_pair(b)) do list[#list + 1] = n end
  for _, n in ipairs((LG.bal_links(b, up_only))) do list[#list + 1] = n end
  local keep = {}
  for _, n in ipairs(list) do if n.valid and not LG.bw_hidden(n) then keep[#keep + 1] = n end end
  return keep
end

-- Everything feeding belt b, walking backwards up the belt (every branch that feeds it, through
-- undergrounds, splitters and balancers), up to the safety cap. both = also downstream.
function LG.bw_line(b, both)
  local seen, list = { [b.unit_number] = true }, { b }
  local head = 1
  while head <= #list and #list < LG.BW.CAP do
    local cur = list[head]
    head = head + 1
    for _, n in ipairs(LG.bw_next(cur, not both)) do
      if n.valid and n.unit_number and not seen[n.unit_number] and LG.BELT_TYPES[n.type] then
        seen[n.unit_number] = true
        list[#list + 1] = n
      end
    end
  end
  return list
end

-- Belts along the shortest way from a to b (following the belt), or nil.
function LG.bw_path(a, b)
  local par = { [a.unit_number] = 0 }
  local list = { a }
  local head = 1
  while head <= #list and #list < LG.BW.CAP do
    local cur = list[head]
    head = head + 1
    if cur.unit_number == b.unit_number then
      local path, u = {}, cur
      local byun = {}
      for _, e in ipairs(list) do byun[e.unit_number] = e end
      while u do
        path[#path + 1] = u
        local pu = par[u.unit_number]
        u = pu ~= 0 and byun[pu] or nil
      end
      return path
    end
    for _, n in ipairs(LG.bw_next(cur)) do
      if n.valid and n.unit_number and par[n.unit_number] == nil and LG.BELT_TYPES[n.type] then
        par[n.unit_number] = cur.unit_number
        list[#list + 1] = n
      end
    end
  end
end

-- Mark record for belt b: position, direction and upstream neighbours, kept so the marks
-- draw without looking the belts up again.
function LG.bw_store(m, b)
  local p = b.position
  local up = {}
  for _, nb in ipairs(LG.bw_next(b, true)) do
    if nb.valid and nb.unit_number then up[#up + 1] = nb.unit_number end
  end
  m[b.unit_number] = { x = p.x, y = p.y, d = b.direction, up = up }
end

function LG.bw_set(surface, belts, on)
  storage.lg_marks = storage.lg_marks or {}
  local m = storage.lg_marks[surface.name]
  if not m then m = {}; storage.lg_marks[surface.name] = m end
  local n = 0
  for _, b in ipairs(belts) do
    local u = b.unit_number
    if u and b.valid then
      if on then
        if not m[u] then n = n + 1 end
        LG.bw_store(m, b)
      elseif m[u] then
        m[u] = nil
        n = n + 1
      end
    end
  end
  LG.bw_changed(surface)
  return n
end

-- After marks change: lines redrawn, every provider traced again, overlays rebuilt.
function LG.bw_changed(surface)
  storage.lg_mark_lines = storage.lg_mark_lines or {}
  storage.lg_mark_lines[surface.name] = nil
  -- traces go stale but stay in use until their replacements are in, so the boxes don't
  -- regroup (and the selection doesn't jump) while the new ones are worked out
  for _, r in pairs(storage.lg_trace or {}) do r.t = -LG.CL.TRACE_TTL end
  storage.lg_tq_set = {}
  local d = LG.data()
  d.cl = {}
  for index in pairs(storage.tr_players or {}) do
    local st = get_state(index)
    if st and st.tr_map and st.tr_map.data then st.tr_map.data.t = -LG.TR.EVERY end
  end
end

function LG.bw_count()
  local n = 0
  for _, m in pairs(storage.lg_marks or {}) do for _ in pairs(m) do n = n + 1 end end
  return n
end

function LG.bw_clear_all()
  storage.lg_marks = {}
  storage.lg_mark_lines = {}
  for _, s in pairs(game.surfaces) do LG.bw_changed(s) end
end

-- Merged lines of a surface's marked belts (cached; belts that are gone lose their mark).
function LG.bw_lines(surface)
  local marks = storage.lg_marks and storage.lg_marks[surface.name]
  if not (marks and next(marks)) then return {} end
  storage.lg_mark_lines = storage.lg_mark_lines or {}
  local c = storage.lg_mark_lines[surface.name]
  if c and game.tick - c.t < LG.BW.LINES_TTL then return c.lines end
  local edges = {}
  local DIR = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }
  for u, rec in pairs(marks) do
    if type(rec) == "table" then
      local linked = false
      for _, nu in ipairs(rec.up or {}) do
        local q = marks[nu]
        if type(q) == "table" then
          edges[#edges + 1] = { q.x, q.y, rec.x, rec.y }
          linked = true
        end
      end
      if not linked then
        -- start of a marked stretch: half a tile behind its centre
        local v = DIR[rec.d] or { 0, 0 }
        edges[#edges + 1] = { rec.x - v[1] * 0.5, rec.y - v[2] * 0.5, rec.x, rec.y }
      end
    else
      marks[u] = nil   -- (older format)
    end
  end
  local lines = LG.merge_lines(edges)
  storage.lg_mark_lines[surface.name] = { t = game.tick, lines = lines }
  return lines
end

-- Put the tool in the player's hand.
function LG.bw_give(player)
  local cs = player.cursor_stack
  if not cs then return end
  if cs.valid_for_read and cs.name == LG.BW.TOOL then return end
  if not player.clear_cursor() then return end
  pcall(function() cs.set_stack { name = LG.BW.TOOL, count = 1 } end)
end

function LG.bw_say(player, pos, msg)
  pcall(function() player.create_local_flying_text { text = msg, position = pos } end)
end

-- One belt from a selection: the only one, else the one nearest the middle of a small box.
function LG.bw_pick(e)
  local list = e.entities or {}
  if #list == 1 then return list[1] end
  local a = e.area
  local w, h = a.right_bottom.x - a.left_top.x, a.right_bottom.y - a.left_top.y
  if #list == 0 or w > 2.5 or h > 2.5 then return nil end
  local cx, cy = (a.left_top.x + a.right_bottom.x) / 2, (a.left_top.y + a.right_bottom.y) / 2
  local best, bd
  for _, b in ipairs(list) do
    local p = b.position
    local dd = (p.x - cx) ^ 2 + (p.y - cy) ^ 2
    if not bd or dd < bd then best, bd = b, dd end
  end
  return best
end

-- mode: "line" (click), "point" (Shift-click twice), "unmark" (right-click)
function LG.bw_select(e, mode)
  if e.item ~= LG.BW.TOOL then return end
  local player = game.get_player(e.player_index)
  if not player then return end
  local st = get_state(player.index)
  local a = e.area
  local at = { (a.left_top.x + a.right_bottom.x) / 2, (a.left_top.y + a.right_bottom.y) / 2 }
  local b = LG.bw_pick(e)
  if not (b and b.valid and b.unit_number) then
    LG.bw_say(player, at, { "production-plus.bw-click-a-belt" })
    return
  end
  local surface = b.surface
  if mode == "line" then
    st.bw_p1 = nil
    local n = LG.bw_set(surface, LG.bw_line(b), true)
    LG.bw_say(player, at, { "production-plus.bw-marked", n })
  elseif mode == "unmark" then
    st.bw_p1 = nil
    local n = LG.bw_set(surface, LG.bw_line(b), false)
    LG.bw_say(player, at, { "production-plus.bw-unmarked", n })
  else
    local p1 = st.bw_p1
    local first
    if p1 and p1.s == surface.name then
      pcall(function()
        for _, c in ipairs(surface.find_entities_filtered { position = { p1.x, p1.y }, type = LG.BW.TYPES }) do
          if c.unit_number == p1.u then first = c end
        end
      end)
    end
    if not (first and first.valid) or first.unit_number == b.unit_number then
      local bp = b.position
      st.bw_p1 = { u = b.unit_number, s = surface.name, x = bp.x, y = bp.y }
      LG.bw_say(player, at, { "production-plus.bw-start" })
      return
    end
    st.bw_p1 = nil
    local path = LG.bw_path(first, b)
    if not path then
      LG.bw_say(player, at, { "production-plus.bw-no-path" })
      return
    end
    local n = LG.bw_set(surface, path, true)
    LG.bw_say(player, at, { "production-plus.bw-marked", n })
  end
end

-- Trace one provider chest back to the machines feeding it.
function LG.trace(chest, limit)
  local surface = chest.surface
  local machines, belts, nbelts = {}, {}, 0
  -- item filter for anything past a chest: what's on the belts next to the provider and what
  -- the provider holds; both known -> only items in both (a filter splitter may take some off
  -- the belt), one known -> that one, none -> don't go past chests at all
  local bitems, nread, flt, fsrc, dstop = {}, 0, nil, nil, false
  local function items_on(b)
    local set, any = {}, false
    pcall(function()
      for i = 1, b.get_max_transport_line_index() do
        for _, it in ipairs(b.get_transport_line(i).get_contents()) do set[it.name] = true; any = true end
      end
    end)
    return any and set or nil
  end
  local function filter()
    if fsrc then return flt end
    local pi, pany = {}, false
    pcall(function()
      for _, it in ipairs(chest.get_inventory(defines.inventory.chest).get_contents()) do pi[it.name] = true; pany = true end
    end)
    local bany = next(bitems) ~= nil
    if bany and pany then
      local both = {}
      for k in pairs(bitems) do if pi[k] then both[k] = true end end
      if next(both) then flt, fsrc = both, "both" else flt, fsrc = pi, "chest" end
    elseif bany then flt, fsrc = bitems, "belt"
    elseif pany then flt, fsrc = pi, "chest"
    else flt, fsrc = nil, "none" end
    return flt
  end
  local function hits(set)
    local f = filter()
    if not f then return false end
    for k in pairs(set) do if f[k] then return true end end
    return false
  end
  local function add_machine(m, d)
    if not (LG.is_machine(m) and m.unit_number) then return end
    if d > 0 then
      -- past a chest: only machines making a filtered item
      local o = LG.machine_out(m)
      if not o then return end
      local set = {}
      for _, it in ipairs(o.list) do set[it.name] = true end
      if not hits(set) then return end
    end
    machines[m.unit_number] = m
  end
  local queue = {}
  local bdepth = {}
  -- belts marked with the Belt walk tool don't count toward the limit (safety cap still applies)
  local marks = storage.lg_marks and storage.lg_marks[surface.name] or {}
  local total, edges, stop = 0, {}, nil
  local function add_belt(b, from, d)
    if b and b.valid and b.unit_number and not belts[b.unit_number] and not LG.bw_hidden(b) then
      if d > 0 then
        -- past a chest: skip belts carrying none of the filtered items (empty ones go on)
        local its = items_on(b)
        if its and not hits(its) then return end
      elseif nread < LG.ITEM_READS then
        nread = nread + 1
        local its = items_on(b)
        if its then for k in pairs(its) do bitems[k] = true end end
      end
      local free = marks[b.unit_number]
      if total >= LG.BW.CAP or (not free and nbelts >= limit) then
        if not stop then local p = b.position; stop = { p.x, p.y } end
        return
      end
      belts[b.unit_number] = b
      bdepth[b.unit_number] = d
      total = total + 1
      if not free then nbelts = nbelts + 1 end
      queue[#queue + 1] = b
      if from and #edges < LG.BW.EDGES then
        local p, q = b.position, from.position
        edges[#edges + 1] = { p.x, p.y, q.x, q.y }
      end
    end
  end
  -- chests in between (provider -> chest -> machines): the trace goes on through them, at most
  -- LG.CHEST_DEPTH deep, and past them only for the filtered items
  local chests, nchests = { [chest.unit_number or 0] = true }, 0
  local via = {}   -- chests and balancers the trace went through (a port dot on the map)
  local bal_seen = {}
  local feeders
  local function source(e, to, d)
    if not (e and e.valid) then return end
    if LG.is_machine(e) then add_machine(e, d)
    elseif LG.BELT_TYPES[e.type] then add_belt(e, to, d)
    elseif LG.CHEST_TYPES[e.type] and e.unit_number and not chests[e.unit_number] and nchests < LG.CHESTS_MAX then
      if d + 1 > LG.CHEST_DEPTH or not filter() then
        dstop = true
        if not stop then local p = e.position; stop = { p.x, p.y } end
        return
      end
      chests[e.unit_number] = true
      nchests = nchests + 1
      local cp = e.position
      via[#via + 1] = { cp.x, cp.y }
      if to and #edges < LG.BW.EDGES then
        local p, q = e.position, to.position
        edges[#edges + 1] = { p.x, p.y, q.x, q.y }
      end
      feeders(e, d + 1)
    end
  end
  -- what puts items into a container: inserters dropping into it, loaders loading it
  feeders = function(target, d)
    local tb = target.bounding_box
    local ok, near = pcall(function()
      return surface.find_entities_filtered { area = { { tb.left_top.x - 3, tb.left_top.y - 3 }, { tb.right_bottom.x + 3, tb.right_bottom.y + 3 } },
        type = { "inserter", "loader", "loader-1x1" }, force = chest.force }
    end)
    for _, e in ipairs(ok and near or {}) do
      pcall(function()
        if e.type == "inserter" then
          if e.drop_target == target then source(e.pickup_target, target, d) end
        elseif e.loader_container == target and e.loader_type == "input" then
          add_belt(e, target ~= chest and target or nil, d)
        end
      end)
    end
  end
  feeders(chest, 0)
  -- walk the belts upstream; inserters onto those belts (marked ones included) and loaders
  -- emptying a chest go back through source(), so chests along the way carry the trace on,
  -- and any belts found that way are walked in the next round
  local head = 1
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  local seen_ins = {}
  for _ = 1, 20 do
    while head <= #queue do
      local b = queue[head]
      head = head + 1
      local d = bdepth[b.unit_number] or 0
      local p = b.position
      x1, y1, x2, y2 = math.min(x1, p.x), math.min(y1, p.y), math.max(x2, p.x), math.max(y2, p.y)
      -- each link looked up on its own, so one that fails can't hide the others
      if b.type == "loader" or b.type == "loader-1x1" then
        pcall(function() if b.loader_type == "output" then source(b.loader_container, b, d) end end)
      end
      pcall(function() for _, n in ipairs(b.belt_neighbours.inputs or {}) do add_belt(n, b, d) end end)
      for _, n in ipairs(LG.bw_pair(b)) do add_belt(n, b, d) end
      -- across a scripted balancer: from its centre to this belt, and on from every belt feeding it
      local bl, bc = LG.bal_links(b, true)
      if #bc > 0 then
        local c = bc[1]
        local ck = string.format("%.1f,%.1f", c[1], c[2])
        if not bal_seen[ck] then
          bal_seen[ck] = true
          via[#via + 1] = { c[1], c[2] }
          if #edges < LG.BW.EDGES then edges[#edges + 1] = { c[1], c[2], p.x, p.y } end
          local hub = { position = { x = c[1], y = c[2] } }
          for _, n in ipairs(bl) do add_belt(n, hub, d) end
        elseif #edges < LG.BW.EDGES then
          edges[#edges + 1] = { c[1], c[2], p.x, p.y }
        end
      end
    end
    if total == 0 then break end
    local ok2, ins = pcall(function()
      return surface.find_entities_filtered { area = { { x1 - 3, y1 - 3 }, { x2 + 3, y2 + 3 } }, type = "inserter", force = chest.force }
    end)
    for _, e in ipairs(ok2 and ins or {}) do
      pcall(function()
        if e.unit_number and seen_ins[e.unit_number] then return end
        local dt = e.drop_target
        if dt and dt.valid and dt.unit_number and belts[dt.unit_number] then
          if e.unit_number then seen_ins[e.unit_number] = true end
          source(e.pickup_target, dt, bdepth[dt.unit_number] or 0)
        end
      end)
    end
    if head > #queue then break end
  end
  -- what the filter was (only set when the trace went past a chest)
  local fl = nil
  if fsrc and flt then
    fl = {}
    for k in pairs(flt) do fl[#fl + 1] = k end
    table.sort(fl)
  end
  -- summarise
  local recipes, prod, n, ms = {}, {}, 0, {}
  for u, m in pairs(machines) do
    local o = LG.machine_out(m)
    if o then
      n = n + 1
      recipes[o.recipe] = true
      local out = {}
      for _, it in ipairs(o.list) do prod[it.name] = (prod[it.name] or 0) + it.rate; out[it.name] = it.rate end
      local run = false
      pcall(function() run = m.status == defines.entity_status.working end)
      ms[#ms + 1] = { u = u, n = m.name, out = out, run = run }
    end
  end
  local lines = LG.merge_lines(edges)
  local surf, cpos = surface.name, { chest.position.x, chest.position.y }
  if n == 0 then return { none = true, belts = nbelts, lines = lines, stop = stop, flt = fl, fsrc = fsrc, dstop = dstop, via = via, surf = surf, pos = cpos } end
  local rl = {}
  for r in pairs(recipes) do rl[#rl + 1] = r end
  table.sort(rl)
  local main, mv = nil, -1
  for nm, v in pairs(prod) do if v > mv then main, mv = nm, v end end
  return { sig = table.concat(rl, ","), main = main, machines = n, cap = prod, belts = nbelts, ms = ms, lines = lines, stop = stop,
    flt = fl, fsrc = fsrc, dstop = dstop, via = via, surf = surf, pos = cpos }
end

-- Run queued traces a few at a time (while the overlay or the Logistics tab is open).
function LG.trace_step(limit)
  local q = storage.lg_tq
  if not (q and #q > 0) then return end
  storage.lg_trace = storage.lg_trace or {}
  for _ = 1, LG.CL.TRACES_PER_STEP do
    local job = table.remove(q)
    if not job then break end
    local e = job.e
    if e and e.valid then
      local r = LG.trace(e, limit)
      r.t, r.lim = game.tick, limit
      storage.lg_trace[job.un] = r
    end
  end
  if #q == 0 then
    storage.lg_tq_done = game.tick
    -- traffic overlays show the new traces right away
    for index in pairs(storage.tr_players or {}) do
      local st = get_state(index)
      if st and st.tr_map and st.tr_map.data then st.tr_map.data.t = -LG.TR.EVERY end
    end
  end
end

-- Trace result for a provider chest; queues a trace when missing or stale.
function LG.trace_of(e, limit)
  storage.lg_trace = storage.lg_trace or {}
  local un = e.unit_number
  local r = storage.lg_trace[un]
  -- (a trace from before 0.3.4 has no belt lines to draw: redo it)
  if r and r.lines and game.tick - r.t < LG.CL.TRACE_TTL and r.lim == limit then return r end
  storage.lg_tq = storage.lg_tq or {}
  storage.lg_tq_set = storage.lg_tq_set or {}
  local qs = storage.lg_tq_set[un]
  if not qs or game.tick - qs > 600 then
    storage.lg_tq_set[un] = game.tick
    table.insert(storage.lg_tq, 1, { un = un, e = e })
  end
  return r   -- the old result (if any) until the new one is in
end

-- Spatial groups of points sharing a signature.
-- Half size of a chest in tiles (x, y); 0.5 when unknown.
function LG.half(o)
  local w, h = 1, 1
  pcall(function() w, h = o.tile_width or 1, o.tile_height or 1 end)
  return w / 2, h / 2
end

-- Groups for the map: chests whatever they hold join when the gap between their edges is
-- at most `near` tiles; chests with the same signature also join up to L tiles apart.
-- Members come out left to right, then top to bottom.
function LG.near_groups(pts, L, near)
  local parent = {}
  local function find(i)
    while parent[i] ~= i do parent[i] = parent[parent[i]]; i = parent[i] end
    return i
  end
  local cells = {}
  for i, p in ipairs(pts) do
    parent[i] = i
    local k = math.floor(p.x / L) .. "," .. math.floor(p.y / L)
    cells[k] = cells[k] or {}
    table.insert(cells[k], i)
  end
  for i, p in ipairs(pts) do
    local cx, cy = math.floor(p.x / L), math.floor(p.y / L)
    for dx = -1, 1 do for dy = -1, 1 do
      for _, j in ipairs(cells[(cx + dx) .. "," .. (cy + dy)] or {}) do
        if j > i then
          local q = pts[j]
          local gx = math.abs(p.x - q.x) - (p.hw or 0.5) - (q.hw or 0.5)
          local gy = math.abs(p.y - q.y) - (p.hh or 0.5) - (q.hh or 0.5)
          local join = (gx <= near + 0.01 and gy <= near + 0.01)
            or (p.sig == q.sig and (p.x - q.x) ^ 2 + (p.y - q.y) ^ 2 <= L * L)
          if join then
            local a, b = find(i), find(j)
            if a ~= b then parent[b] = a end
          end
        end
      end
    end end
  end
  local by, groups = {}, {}
  for i, p in ipairs(pts) do
    local r = find(i)
    local g = by[r]
    if not g then g = { sig = p.sig, members = {} }; by[r] = g; groups[#groups + 1] = g end
    if g.sig ~= p.sig then g.mixed = true end
    g.members[#g.members + 1] = p
  end
  for _, g in ipairs(groups) do
    table.sort(g.members, function(a, b)
      if math.abs(a.x - b.x) > 0.01 then return a.x < b.x end
      if a.y ~= b.y then return a.y < b.y end
      return a.un < b.un
    end)
  end
  return groups
end

function LG.link_groups(pts, L)
  local by = {}
  for i, p in ipairs(pts) do
    by[p.sig] = by[p.sig] or {}
    table.insert(by[p.sig], i)
  end
  local groups = {}
  for sig, idxs in pairs(by) do
    local cells = {}
    for _, i in ipairs(idxs) do
      local p = pts[i]
      local k = math.floor(p.x / L) .. "," .. math.floor(p.y / L)
      cells[k] = cells[k] or {}
      table.insert(cells[k], i)
    end
    local seen = {}
    for _, i0 in ipairs(idxs) do
      if not seen[i0] then
        seen[i0] = true
        local g = { sig = sig, members = {} }
        local stack = { i0 }
        while #stack > 0 do
          local i = table.remove(stack)
          local p = pts[i]
          g.members[#g.members + 1] = p
          local cx, cy = math.floor(p.x / L), math.floor(p.y / L)
          for dx = -1, 1 do for dy = -1, 1 do
            for _, j in ipairs(cells[(cx + dx) .. "," .. (cy + dy)] or {}) do
              if not seen[j] then
                local q = pts[j]
                if (p.x - q.x) ^ 2 + (p.y - q.y) ^ 2 <= L * L then seen[j] = true; stack[#stack + 1] = j end
              end
            end
          end end
        end
        groups[#groups + 1] = g
      end
    end
  end
  return groups
end

-- Chest groups of one network (cached 5 s): requesters by request settings,
-- providers by the machines feeding them (or by what they hold until traced).
function LG.chest_groups(player, net, key)
  local d = LG.data()
  d.cl = d.cl or {}
  local c = d.cl[key]
  if c and game.tick - c.t < LG.CL.EVERY and not (storage.lg_tq_done and storage.lg_tq_done >= c.t) then return c end
  local limit = LG.belt_limit(player)
  storage.lg_limit = limit
  local req, prov = {}, {}
  local seen = {}
  pcall(function()
    for i, pt in ipairs(net.requester_points) do
      if i > 4000 then break end
      local o = pt.owner
      if o and o.valid and o.type == "logistic-container" and o.unit_number and not seen[o.unit_number] then
        local mode = o.prototype.logistic_mode
        if mode == "requester" or mode == "buffer" then
          seen[o.unit_number] = true
          local parts, want = {}, {}
          for _, f in ipairs(pt.filters or {}) do
            local nm = LG.qname(f.name)
            if nm and (f.count or 0) > 0 and prototypes.item[nm] then
              local q = LG.qname(f.quality) or "normal"
              parts[#parts + 1] = nm .. (q ~= "normal" and ("@" .. q) or "")
              want[nm] = (want[nm] or 0) + f.count
            end
          end
          if #parts > 0 then
            table.sort(parts)
            local have, inc = {}, {}
            for nm in pairs(want) do have[nm] = o.get_item_count(nm) end
            for k2, v in pairs(pt.targeted_items_deliver or {}) do
              local nm, cnt
              if type(v) == "table" then nm, cnt = LG.qname(v.name), v.count or 0 else nm, cnt = LG.qname(k2), v end
              if nm and want[nm] then inc[nm] = (inc[nm] or 0) + (tonumber(cnt) or 0) end
            end
            local p = o.position
            local hw, hh = LG.half(o)
            req[#req + 1] = { un = o.unit_number, x = p.x, y = p.y, hw = hw, hh = hh, sig = table.concat(parts, ","), want = want, have = have, inc = inc }
          end
        end
      end
    end
  end)
  pcall(function()
    for i, pt in ipairs(net.provider_points) do
      if i > 4000 then break end
      local o = pt.owner
      if o and o.valid and o.type == "logistic-container" and o.unit_number and not seen[o.unit_number] then
        local mode = o.prototype.logistic_mode
        if mode == "passive-provider" or mode == "active-provider" then
          seen[o.unit_number] = true
          local p = o.position
          local tr = LG.trace_of(o, limit)
          local sig, main, machines, cap
          if tr and not tr.none then
            sig, main, machines, cap = "m:" .. tr.sig, tr.main, tr.machines, tr.cap
          else
            -- not traced (yet), or nothing feeds it from a machine: what it holds
            local inv = o.get_inventory(defines.inventory.chest)
            local best, bv = nil, 0
            if inv then for _, it in ipairs(inv.get_contents()) do if it.count > bv then best, bv = it.name, it.count end end end
            main = best
            sig = "i:" .. (best or "?")
          end
          local hw, hh = LG.half(o)
          prov[#prov + 1] = { un = o.unit_number, x = p.x, y = p.y, hw = hw, hh = hh, sig = sig, main = main, machines = machines, cap = cap,
            traced = tr ~= nil, ms = tr and tr.ms, flt = tr and tr.flt, fsrc = tr and tr.fsrc, dstop = tr and tr.dstop }
        end
      end
    end
  end)
  local groups = {}
  for _, g in ipairs(LG.near_groups(req, LG.CL.LINK, LG.CL.NEAR)) do g.kind = "req"; groups[#groups + 1] = g end
  for _, g in ipairs(LG.near_groups(prov, LG.CL.LINK, LG.CL.NEAR)) do g.kind = "prov"; groups[#groups + 1] = g end
  c = { t = game.tick, groups = groups }
  d.cl[key] = c
  return c
end

-- Clusters for the overlay and the Flow sub-tab: the chest groups plus any other trip
-- end (storage chests, hand-filled chests) grouped by the item delivered.
function LG.clusters(player, net, key, trips, minutes)
  local c = LG.chest_groups(player, net, key)
  local areas, area_of = {}, {}
  local function finish(a)
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for _, m in ipairs(a.members) do
      local hw, hh = m.hw or 0.5, m.hh or 0.5
      x1, y1, x2, y2 = math.min(x1, m.x - hw), math.min(y1, m.y - hh), math.max(x2, m.x + hw), math.max(y2, m.y + hh)
    end
    local P = LG.CL.PAD
    a.x1, a.y1, a.x2, a.y2 = x1 - P, y1 - P, x2 + P, y2 + P
    a.anchor = a.members[1].un
    for _, m in ipairs(a.members) do if m.un < a.anchor then a.anchor = m.un end end
    a.key = key .. "#" .. a.kind .. tostring(a.anchor)
    a.out, a.inn = {}, {}
    for _, m in ipairs(a.members) do area_of[m.un] = a end
    areas[#areas + 1] = a
  end
  for _, g in ipairs(c.groups) do
    local a = { kind = g.kind, sig = g.sig, members = g.members }
    if g.kind == "req" then
      local want, have, inc = {}, {}, {}
      for _, m in ipairs(g.members) do
        for nm, v in pairs(m.want) do
          want[nm] = (want[nm] or 0) + v
          have[nm] = (have[nm] or 0) + math.min(m.have[nm] or 0, v)
          inc[nm] = (inc[nm] or 0) + (m.inc[nm] or 0)
        end
      end
      a.want, a.have, a.inc = want, have, inc
    else
      local cap, mach = {}, 0
      -- the item most of its chests hold names the area
      local cnt, best = {}, 0
      for _, m in ipairs(g.members) do
        if m.main then
          cnt[m.main] = (cnt[m.main] or 0) + 1
          if cnt[m.main] > best then best, a.main = cnt[m.main], m.main end
        end
      end
      for _, m in ipairs(g.members) do
        if m.cap then mach = math.max(mach, m.machines or 0); for nm, v in pairs(m.cap) do cap[nm] = math.max(cap[nm] or 0, v) end end
      end
      a.machines, a.cap = mach > 0 and mach or nil, mach > 0 and cap or nil
    end
    finish(a)
  end
  -- trip ends outside every group
  local loose = {}
  local lseen = {}
  for _, e in pairs(trips) do
    for _, side in ipairs({ { e.src, e.sp }, { e.dst, e.dp } }) do
      local un, p = side[1], side[2]
      if un and p and not area_of[un] and not lseen[un] then
        lseen[un] = true
        loose[#loose + 1] = { un = un, x = p.x, y = p.y, sig = "t:" .. e.item, main = e.item }
      end
    end
  end
  for _, g in ipairs(LG.link_groups(loose, LG.CL.LINK)) do
    finish({ kind = "loose", sig = g.sig, members = g.members, main = g.members[1].main })
  end
  for _, e in pairs(trips) do
    local sa, da = e.src and area_of[e.src], area_of[e.dst]
    if sa then sa.out[e.item] = (sa.out[e.item] or 0) + e.n end
    if da then da.inn[e.item] = (da.inn[e.item] or 0) + e.n end
  end
  -- requester status: green fine, yellow bots short, red not enough in the network
  for _, a in ipairs(areas) do
    local tin = 0
    for _, v in pairs(a.inn) do tin = tin + v end
    a.rate_in = tin / math.max(minutes or 1, 1 / 6)
    if a.kind == "req" then
      local w, h, miss, short = 0, 0, 0, false
      for nm, v in pairs(a.want) do
        w, h = w + v, h + a.have[nm]
        local m = math.max(0, v - a.have[nm] - (a.inc[nm] or 0))
        if m > 0 then
          miss = miss + m
          local avail = 0
          pcall(function() avail = net.get_item_count(nm) end)
          a.avail = a.avail or {}
          a.avail[nm] = math.max(0, avail)
          if math.max(0, avail) < m then short = true end
        end
      end
      a.fill = w > 0 and h / w or 1
      a.miss = miss
      a.state = a.fill >= 0.9 and 0 or (short and 2 or 1)
      -- each chest on its own: the meter's segments and the chest picker
      for _, mb in ipairs(a.members) do LG.cl_chest_state(mb, net, a) end
    end
    a.name, a.long = LG.cl_short(a), LG.cl_name(a)
    a.min = minutes
  end
  return areas, area_of
end

-- One requester chest's fill (0..1) and state (0 fine, 1 bots short, 2 not in the network).
function LG.cl_chest_state(mb, net, a)
  local w, h, short = 0, 0, false
  a.avail = a.avail or {}
  for nm, v in pairs(mb.want or {}) do
    local hv = math.min(mb.have[nm] or 0, v)
    w, h = w + v, h + hv
    local m = math.max(0, v - hv - ((mb.inc or {})[nm] or 0))
    if m > 0 then
      if a.avail[nm] == nil then
        local avail = 0
        pcall(function() avail = net.get_item_count(nm) end)
        a.avail[nm] = math.max(0, avail)
      end
      if a.avail[nm] < m then short = true end
    end
  end
  mb.fill = w > 0 and h / w or 1
  mb.state = mb.fill >= 0.9 and 0 or (short and 2 or 1)
end

-- Short name for the map and the Routes panel (the full list is in the Cluster details).
function LG.cl_short(a)
  if a.kind == "req" then return { "production-plus.lg-cl-req-short", #a.members } end
  return LG.cl_name(a)
end

function LG.cl_name(a)
  if a.kind == "req" then
    local list, main, mv = {}, nil, -1
    for nm, v in pairs(a.want) do
      list[#list + 1] = nm
      if v > mv then main, mv = nm, v end
    end
    table.sort(list, function(x, y) return a.want[x] > a.want[y] end)
    local icons = ""
    for i = 1, math.min(4, #list) do icons = icons .. "[item=" .. list[i] .. "]" end
    local proto = prototypes.item[main]
    return { "production-plus.lg-cl-req", icons, proto and proto.localised_name or main, #list > 1 and { "production-plus.lg-cl-more", #list - 1 } or "", #a.members }
  end
  local main = a.main
  local proto = main and prototypes.item[main]
  local nm = proto and proto.localised_name or main or "?"
  if a.kind == "prov" and a.machines then
    return { "production-plus.lg-cl-prov", "[item=" .. main .. "]", nm, a.machines }
  end
  return { "production-plus.lg-cl-items", main and ("[item=" .. main .. "]") or "", nm }
end

---------------------------------------------------------------------------
-- Checks (status dots) per network
---------------------------------------------------------------------------
function LG.requests(net)
  local want, have, incoming, waiting = {}, {}, {}, {}
  local ok = pcall(function()
    for i, pt in ipairs(net.requester_points) do
      if i > 3000 then break end
      local owner = pt.owner
      if owner and owner.valid and owner.type ~= "character" and owner.type ~= "spider-vehicle" then
        local filters = pt.filters or {}
        local tdel = pt.targeted_items_deliver or {}
        for _, f in ipairs(filters) do
          local nm = f.name and (type(f.name) == "string" and f.name or f.name.name)
          local cnt = f.count or 0
          if nm and cnt > 0 and prototypes.item[nm] then
            local h = owner.get_item_count(nm)
            local inc = 0
            for k, v in pairs(tdel) do
              local kn, cnt2
              if type(v) == "table" then
                kn = v.name and (type(v.name) == "string" and v.name or v.name.name); cnt2 = v.count or 0
              else
                kn = type(k) == "string" and k or (type(k) == "table" and k.name and (type(k.name) == "string" and k.name or k.name.name)); cnt2 = v
              end
              if kn == nm then inc = inc + (tonumber(cnt2) or 0) end
            end
            local miss = cnt - h - inc
            want[nm] = (want[nm] or 0) + cnt
            have[nm] = (have[nm] or 0) + h
            incoming[nm] = (incoming[nm] or 0) + inc
            if miss > 0 then waiting[nm] = (waiting[nm] or { n = 0, miss = 0 }); waiting[nm].n = waiting[nm].n + 1; waiting[nm].miss = waiting[nm].miss + miss end
          end
        end
      end
    end
  end)
  local rows = {}
  for nm, w in pairs(waiting) do
    local avail = 0
    pcall(function() avail = net.get_item_count(nm) end)
    avail = math.max(0, avail or 0)   -- the game counts reserved items as negative
    rows[#rows + 1] = { name = nm, want = want[nm], miss = w.miss, n = w.n, avail = avail, short = avail < w.miss, inc = incoming[nm] or 0 }
  end
  table.sort(rows, function(a, b)
    if a.short ~= b.short then return a.short end
    return a.miss > b.miss
  end)
  return rows, want
end

function LG.storage_info(net, want)
  local chests, slots, used, items, junk = 0, 0, 0, {}, {}
  pcall(function()
    for i, pt in ipairs(net.storage_points) do
      if i > 3000 then break end
      local o = pt.owner
      local inv = o and o.valid and o.get_inventory(defines.inventory.chest)
      if inv then
        chests = chests + 1
        slots = slots + #inv
        used = used + (#inv - inv.count_empty_stacks())
        for _, it in ipairs(inv.get_contents()) do
          local nm = it.name
          items[nm] = (items[nm] or 0) + it.count
        end
      end
    end
  end)
  for nm, n in pairs(items) do if not (want and want[nm]) then junk[#junk + 1] = { name = nm, n = n } end end
  table.sort(junk, function(a, b) return a.n > b.n end)
  local buffers_empty = 0
  pcall(function()
    for i, pt in ipairs(net.requester_points) do
      if i > 3000 then break end
      local o = pt.owner
      if o and o.valid and o.prototype.logistic_mode == "buffer" then
        local inv = o.get_inventory(defines.inventory.chest)
        if inv and inv.is_empty() and #(pt.filters or {}) > 0 then buffers_empty = buffers_empty + 1 end
      end
    end
  end)
  return { chests = chests, slots = slots, used = used, junk = junk, empty_buffers = buffers_empty }
end

-- Five checks: supply, charging, requests, storage, flow. 0 = ok, 1 = watch, 2 = problem.
function LG.checks(player, nd, net, key)
  local c = {}
  local total = net.all_logistic_robots or 0
  local idle = net.available_logistic_robots or 0
  c.supply = (total > 0 and idle / total < 0.05) and 2 or ((total > 50 and idle / total > 0.6) and 1 or 0)
  local ports = nd.ports or 1
  c.charging = ((nd.q or 0) > math.max(20, ports * 2)) and 2 or (((nd.q or 0) > math.max(10, ports)) and 1 or 0)
  if not nd.chk or game.tick - (nd.chk.t or 0) > 600 then
    local rows, want = LG.requests(net)
    local short = 0
    for _, r in ipairs(rows) do if r.short then short = short + 1 end end
    local si = LG.storage_info(net, want)
    local full = si.slots > 0 and si.used / si.slots or 0
    local trips, mins = LG.trips(key, 10)
    local _, area_of = LG.clusters(player, net, key, trips, mins)
    local routes = LG.routes(trips, area_of, mins)
    nd.chk = { t = game.tick, req = short > 0 and 2 or (#rows > 0 and 1 or 0),
      sto = (si.slots == 0 or full > 0.95) and 2 or ((full > 0.8 or #si.junk > 0) and 1 or 0),
      flow = (routes[1] and routes[1].rate > 600) and 1 or 0 }
  end
  c.requests, c.storage, c.flow = nd.chk.req, nd.chk.sto, nd.chk.flow or 0
  return c
end

---------------------------------------------------------------------------
-- Building the tab
---------------------------------------------------------------------------
LG.COLS = { { k = "name", w = 420 }, { k = "ports", w = 110 }, { k = "bots", w = 200 }, { k = "busy", w = 110 },
  { k = "con", w = 200 }, { k = "checks", w = 520 }, { k = "map", w = 60 } }
LG.DOT = { [0] = { 0.45, 0.75, 0.35 }, [1] = { 0.95, 0.75, 0.25 }, [2] = { 0.95, 0.35, 0.3 } }
LG.DOT_SEL = { [0] = { 0.1, 0.35, 0.05 }, [1] = { 0.45, 0.25, 0.0 }, [2] = { 0.6, 0.05, 0.05 } }   -- readable on the orange selected row

function LG.build(parent, player, st)
  -- fixed size like the other Table views, so the window never changes size
  local f = parent.add { type = "flow", direction = "vertical" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  f.style.vertical_spacing = 0
  local surface = resolve_surface(player, st) or player.surface
  local nets = LG.networks(player.force, surface)
  storage.lg_watch = storage.lg_watch or {}
  storage.lg_watch[player.index] = true
  local view = { surface = surface.name, rows = {}, keys = {} }
  st.lg_view = view
  if #nets == 0 then
    local c = f.add { type = "flow", direction = "vertical" }
    c.style.width = TG.TABLE_W
    c.style.height = TG.TABLE_H
    c.style.horizontal_align = "center"
    c.style.vertical_align = "center"
    local l = c.add { type = "label", caption = { "production-plus.lg-none" } }
    l.style.font = "heading-2"
    l.style.font_color = CLR.LABEL
    view.none = true
    return
  end
  table.sort(nets, function(a, b) return (a.all_logistic_robots or 0) > (b.all_logistic_robots or 0) end)
  local keys = {}
  for i, net in ipairs(nets) do keys[i] = LG.key(surface.name, net) end
  local sel = st.lg_sel
  local found = false
  for _, k in ipairs(keys) do if k == sel then found = true end end
  if not found then sel = keys[1]; st.lg_sel = sel end

  -- network list
  local hdr = f.add { type = "table", column_count = #LG.COLS }
  hdr.style.left_padding = 12
  for _, c in ipairs(LG.COLS) do
    local l = hdr.add { type = "label", style = "caption_label", caption = c.k ~= "map" and { "production-plus.lg-col-" .. c.k } or "",
      tooltip = c.k == "checks" and { "production-plus.lg-checks-tooltip" } or (c.k ~= "map" and { "production-plus.lg-col-" .. c.k .. "-tooltip" } or nil) }
    l.style.width = c.w
  end
  local sp = f.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = 150
  sp.style.width = TG.TABLE_W
  for i, net in ipairs(nets) do
    local key = keys[i]
    local on = key == sel
    local tags = { pp = "lg_sel", key = key }
    local fr = sp.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tags }
    fr.style.width = TG.TABLE_W - 24
    local t = fr.add { type = "table", column_count = #LG.COLS, tags = tags }
    t.style.left_padding = 6
    local row = { net = net, frame = fr, on = on }
    for _, c in ipairs(LG.COLS) do
      local cell = t.add { type = "flow", direction = "horizontal", tags = tags }
      cell.style.width = c.w
      cell.style.vertical_align = "center"
      if c.k == "name" then
        if st.lg_ren == key then
          local tf = cell.add { type = "textfield", text = LG.data().names[key] or "", tags = { pp = "lg_name", key = key } }
          tf.style.width = c.w - 40
          tf.focus()
        else
          row.name = cell.add { type = "label", caption = LG.name(player, surface, net, key), tags = tags,
            tooltip = { "production-plus.lg-col-name-tooltip" } }
          row.name.style.maximal_width = c.w - 40
          if on then row.name.style.font_color = CLR.SELECTED_TEXT end
        end
        cell.add { type = "sprite-button", style = "mini_button", sprite = pick_sprite("utility/rename_icon", "utility/rename_icon_small_white", "utility/questionmark"),
          tags = { pp = "lg_ren", key = key }, tooltip = { "production-plus.lg-rename-tooltip" } }
      elseif c.k == "checks" then
        row.dots = {}
        for _, ck in ipairs(LG.SUBS) do
          local ckk = ck == "bots" and "supply" or ck
          local dl = cell.add { type = "label", caption = { "", "● ", { "production-plus.lg-check-" .. ckk } }, tags = { pp = "lg_sub", key = key, sub = ck },
            tooltip = { "production-plus.lg-check-" .. ckk .. "-tooltip" } }
          dl.style.right_padding = 6
          row.dots[ckk] = dl
        end
      elseif c.k == "map" then
        cell.add { type = "sprite-button", style = "tool_button", sprite = "utility/map", tags = { pp = "lg_map", key = key },
          tooltip = { "production-plus.lg-map-tooltip" } }
      else
        row[c.k] = cell.add { type = "label", caption = "", tags = tags, tooltip = { "production-plus.lg-col-" .. c.k .. "-tooltip" } }
        if on then row[c.k].style.font_color = CLR.SELECTED_TEXT end
      end
    end
    view.rows[key] = row
  end
  view.keys = keys

  -- graphs: bots | item transit, each with a title and an (i)
  local GW = math.floor((TG.TABLE_W - 8) / 2)
  local tr = f.add { type = "flow", direction = "horizontal" }
  tr.style.horizontal_spacing = 8
  tr.style.top_margin = 4
  local ic = KIND.info_img()
  for _, k in ipairs({ "bots", "items" }) do
    local t = tr.add { type = "flow", direction = "horizontal" }
    t.style.width = GW
    t.style.vertical_align = "center"
    t.style.left_padding = 6
    local l = t.add { type = "label", caption = { "production-plus.lg-g-" .. k } }
    l.style.font_color = { 1, 0.9, 0.75 }
    if ic then
      local s = t.add { type = "sprite", sprite = ic, tooltip = { "production-plus.lg-g-" .. k .. "-tooltip" } }
      s.style.size = 16
      s.style.stretch_image_to_widget_size = true
      s.style.left_margin = 4
    end
  end
  local gr = f.add { type = "flow", direction = "horizontal" }
  gr.style.horizontal_spacing = 8
  add_camera(gr, player, st, 4, "lg_bots", GW)
  add_camera(gr, player, st, 5, "lg_items", GW)
  LG.set_graphs(st, sel)
  local cr = f.add { type = "flow", direction = "horizontal" }
  cr.style.left_margin = GW + 8 + 6
  cr.style.horizontal_spacing = 4
  view.chips = cr
  LG.chips(st, view)

  -- sub-tabs
  local tabs = f.add { type = "flow", direction = "horizontal" }
  tabs.style.top_margin = 6
  tabs.style.left_padding = 12
  st.lg_sub = st.lg_sub or "bots"
  for _, sk in ipairs(LG.SUBS) do
    toggle_button(tabs, { "production-plus.lg-sub-" .. sk }, { pp = "lg_sub", sub = sk }, st.lg_sub == sk)
  end
  local body = f.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  body.style.width = TG.TABLE_W
  body.style.vertically_stretchable = true
  body.style.left_padding = 12
  view.body = body
end

-- Graph lines for the selected network.
function LG.set_graphs(st, key)
  local g4, g5 = st.graphs[4], st.graphs[5]
  if g4 and g4.sig ~= "lgb|" .. key then
    g4.descs = {
      { custom = true, lg = true, net = key, f = 2, bkey = "lg|" .. key .. "|total", key = "lgtotal", field = 1, color = { r = 0.6, g = 0.6, b = 0.6 }, dash = true,
        sprite = pick_sprite("item/logistic-robot", "utility/questionmark") },
      { custom = true, lg = true, net = key, f = 1, bkey = "lg|" .. key .. "|busy", key = "lgbusy", field = 1, color = { r = 0.95, g = 0.8, b = 0.2 },
        sprite = pick_sprite("entity/logistic-robot", "item/logistic-robot", "utility/questionmark") },
      { custom = true, lg = true, net = key, f = 3, bkey = "lg|" .. key .. "|queue", key = "lgqueue", field = 1, color = { r = 0.9, g = 0.35, b = 0.3 },
        sprite = pick_sprite("item/roboport", "entity/roboport", "utility/questionmark") },
    }
    g4.sig, g4.dirty = "lgb|" .. key, true
  end
  if g5 then
    -- top items over the visible history
    local rec = LG.data().rec[key]
    local ring = rec and rec[LG.gkey(st)]
    local tot = {}
    if ring then for _, s in pairs(ring) do for nm, v in pairs(s[4] or {}) do tot[nm] = (tot[nm] or 0) + v end end end
    local list = {}
    for nm, v in pairs(tot) do list[#list + 1] = { nm, v } end
    table.sort(list, function(a, b) return a[2] > b[2] end)
    local descs, names = {}, {}
    -- the highlighted item is always one of the lines
    local hl = st.lg_hl
    if hl then
      local found = false
      for i = 1, math.min(#list, LG.TOP) do if list[i][1] == hl then found = true end end
      if not found then table.insert(list, math.min(#list, LG.TOP - 1) + 1, { hl, 0 }) end
    end
    for i = 1, math.min(#list, LG.TOP) do
      local nm = list[i][1]
      names[i] = nm
      descs[i] = { custom = true, lg = true, net = key, item = nm, bkey = "lgi|" .. key .. "|" .. nm, key = "lgi" .. nm, field = 1,
        color = LG.PALETTE[i], sprite = pick_sprite("item/" .. nm, "utility/questionmark") }
    end
    local sig = "lgi|" .. key .. "|" .. table.concat(names, ",")
    if g5.sig ~= sig then
      g5.descs = descs
      g5.sig, g5.dirty = sig, true
    end
    st.lg_items = names
    LG.hl_apply(st)
  end
end

-- Highlight one item's line on the items graph (thick and bright, the rest dimmed).
function LG.hl_apply(st)
  local g = st.graphs[5]
  if not g then return end
  local key = st.lg_hl and ("lgi" .. st.lg_hl) or nil
  -- auto-fit to the highlighted item's line
  if (g.afit_sig or "") ~= (key or "") then KIND.set_fit(st, g, key, key) end
  if g.hover == key then return end
  g.hover = key
  for si, segs in pairs(g.segs or {}) do
    local color, width = seg_style(g, si)
    for _, obj in pairs(segs) do
      if obj.valid then obj.color = color; obj.width = width end
    end
    local ic = g.icons and g.icons[si]
    if ic and ic.objs.lead.valid then ic.objs.lead.color = color end
  end
end

-- Item chips under the items graph: the line colours; click to highlight.
function LG.chips(st, view)
  local fl = view.chips
  if not (fl and fl.valid) then return end
  local items = st.lg_items or {}
  local sig = table.concat(items, ",") .. "|" .. tostring(st.lg_hl)
  if view.chip_sig == sig then return end
  view.chip_sig = sig
  fl.clear()
  for i, nm in ipairs(items) do
    local c = fl.add { type = "flow", direction = "vertical" }
    c.style.vertical_spacing = 0
    local b = c.add { type = "sprite-button", style = "slot_button", sprite = pick_sprite("item/" .. nm, "fluid/" .. nm, "utility/questionmark"),
      tags = { pp = "lg_hl", item = nm }, toggled = st.lg_hl == nm,
      tooltip = { "production-plus.lg-chip-tooltip", prototypes.item[nm] and prototypes.item[nm].localised_name or nm } }
    b.style.size = 24
    local sw = c.add { type = "progressbar", value = 1 }
    sw.style.width = 24
    sw.style.height = 3
    sw.style.bar_width = 3
    sw.style.color = LG.PALETTE[i] or LG.OTHER
  end
  KIND.zoom_help(fl, "gz-help-lg")
end

-- History for a graph line (see read_buffer).
function LG.read(st, desc, b, n)
  local rec = LG.data().rec[desc.net]
  local sk = LG.gkey(st)
  local ring = rec and rec[sk]
  b.data = {}
  if ring then
    local per_min = 3600 / TICKS_PER_SAMPLE[sk]
    for m = n - SAMPLES - SMOOTH - GROUP, n do
      local s = ring[m]
      if s then
        if desc.item then b.data[m] = { ((s[4] or {})[desc.item] or 0) * per_min }
        else b.data[m] = { s[desc.f] or 0 } end
      end
    end
  end
  b.head = n
end

---------------------------------------------------------------------------
-- Refresh (every second while the tab is open)
---------------------------------------------------------------------------
function LG.fmt(n)
  if n >= 1000 then return string.format("%.1fk", n / 1000) end
  return tostring(math.floor(n + 0.5))
end

-- Same networks as when the tab was built? (New roboports can add, merge or split them.)
function LG.same_nets(player, view)
  local surface = game.surfaces[view.surface]
  if not surface then return true end
  local now = {}
  local n = 0
  for _, net in ipairs(LG.networks(player.force, surface)) do now[LG.key(surface.name, net)] = true; n = n + 1 end
  if n ~= #(view.keys or {}) then return false end
  for _, k in ipairs(view.keys or {}) do if not now[k] then return false end end
  return true
end

-- Returns "rebuild" when the list of networks changed (the caller rebuilds the window).
function LG.refresh(player, st, from_tick)
  local view = st.lg_view
  if not view then return end
  if from_tick and not st.lg_ren and not LG.same_nets(player, view) then return "rebuild" end
  if view.none then return end
  local d = LG.data()
  if st.lg_sel then LG.set_graphs(st, st.lg_sel) end
  LG.chips(st, view)
  for key, row in pairs(view.rows) do
    local net = row.net
    if net.valid and row.frame.valid then
      local nd = d.nets[key] or {}
      local total = net.all_logistic_robots or 0
      local busy = total - (net.available_logistic_robots or 0)
      if row.ports then row.ports.caption = tostring(nd.ports or #net.cells) end
      if row.bots then row.bots.caption = LG.fmt(busy) .. " / " .. LG.fmt(total) end
      if row.busy then
        local pct = total > 0 and busy / total or 0
        row.busy.caption = string.format("%d%%", math.floor(pct * 100 + 0.5))
        local pal = row.on and LG.DOT_SEL or LG.DOT
        row.busy.style.font_color = pct > 0.95 and pal[2] or (pct > 0.8 and pal[1] or pal[0])
      end
      if row.con then
        local ct = net.all_construction_robots or 0
        row.con.caption = LG.fmt(ct - (net.available_construction_robots or 0)) .. " / " .. LG.fmt(ct)
      end
      if row.dots then
        local c = LG.checks(player, nd, net, key)
        local pal = row.on and LG.DOT_SEL or LG.DOT
        for k, dl in pairs(row.dots) do if dl.valid then dl.style.font_color = pal[c[k] or 0] end end
      end
    end
  end
  LG.sub(player, st)
end

-- Sub-tab content is drawn into a recorder first. If its layout matches what is on
-- screen, only captions, colours and tags are updated in place, so the scroll position
-- stays put while the numbers tick; otherwise the body is rebuilt.
function LG.rec_el(spec)
  local el = { spec = spec, style = {}, kids = {} }
  el.add = function(s)
    local c = LG.rec_el(s)
    el.kids[#el.kids + 1] = c
    return c
  end
  return el
end

-- Recorder for GUIs merged with LG.merge where code sets properties after adding
-- (b.enabled = ..., t.style.column_alignments[1] = ...): those land in the spec / style.
function LG.rec2(spec)
  local el = { spec = spec, kids = {} }
  el.style = setmetatable({}, { __index = function(t, k)
    if k == "column_alignments" then local ca = {}; rawset(t, k, ca); return ca end
  end })
  el.add = function(s)
    local c = LG.rec2(s)
    el.kids[#el.kids + 1] = c
    return c
  end
  return setmetatable(el, { __newindex = function(_, k, v) spec[k] = v end, __index = function(_, k) return spec[k] end })
end

-- Apply one recorded style field (column alignments are set one by one).
function LG.set_style(el, name, v)
  if name == "column_alignments" then
    for i, a in pairs(v) do el.style.column_alignments[i] = a end
  else
    el.style[name] = v
  end
end

function LG.shape(node)
  local p = {}
  for _, k in ipairs(node.kids) do
    local sk = {}
    for name in pairs(k.style) do sk[#sk + 1] = name end
    table.sort(sk)
    p[#p + 1] = (k.spec.type or "?") .. "[" .. (k.spec.style or "") .. ";" .. table.concat(sk, ",") .. "](" .. LG.shape(k) .. ")"
  end
  return table.concat(p, ",")
end

function LG.play(real, node, fresh)
  local have = not fresh and real.children
  for i, k in ipairs(node.kids) do
    local el
    if fresh then
      el = real.add(k.spec)
    else
      el = have[i]
      if not (el and el.valid) then return false end
      local s = k.spec
      if s.caption ~= nil then el.caption = s.caption end
      if s.tooltip ~= nil then el.tooltip = s.tooltip end
      if s.tags ~= nil then el.tags = s.tags end
      if s.value ~= nil then el.value = s.value end
      if s.sprite ~= nil then el.sprite = s.sprite end
    end
    for name, v in pairs(k.style) do el.style[name] = v end
    if LG.play(el, k, fresh) == false then return false end
  end
  return true
end

-- Bring what's on screen in line with a recording, element by element. Elements that
-- still match (type, style, direction, which style fields are set) are updated in place;
-- one that doesn't is replaced at its own index, and extra ones are removed. Scroll panes
-- survive, so their scroll position does too, even when rows come and go or change colour.
LG.UPD = { "caption", "tooltip", "tags", "value", "sprite", "enabled", "visible", "toggled", "selected_index" }
function LG.style_sig(k)
  local sk = {}
  for name in pairs(k.style) do sk[#sk + 1] = name end
  table.sort(sk)
  return table.concat(sk, ",")
end

function LG.matches(el, k, sigs, path)
  local s = k.spec
  if not (el and el.valid) or el.type ~= s.type then return false end
  if s.style and el.style.name ~= s.style then return false end
  if s.direction and el.direction ~= s.direction then return false end
  if s.column_count and el.column_count ~= s.column_count then return false end
  return sigs[path] == LG.style_sig(k)
end

function LG.merge(real, node, sigs, path)
  path = path or ""
  local have = real.children
  for i, k in ipairs(node.kids) do
    local p = path .. "/" .. i
    local el = have[i]
    if LG.matches(el, k, sigs, p) then
      local s = k.spec
      -- a drop-down's lines: set only when they changed (setting them resets the pick)
      if s.items ~= nil then
        local isig = table.concat(LG.sig(s.items))
        if sigs[p .. "#items"] ~= isig then
          sigs[p .. "#items"] = isig
          el.items = s.items
          if s.selected_index then el.selected_index = s.selected_index end
        end
      end
      for _, f in ipairs(LG.UPD) do
        if s[f] ~= nil and el[f] ~= s[f] then el[f] = s[f] end
      end
      for name, v in pairs(k.style) do LG.set_style(el, name, v) end
      LG.merge(el, k, sigs, p)
    else
      if el and el.valid then el.destroy() end
      local spec = {}
      for f, v in pairs(k.spec) do spec[f] = v end
      spec.index = i
      el = real.add(spec)
      for name, v in pairs(k.style) do LG.set_style(el, name, v) end
      sigs[p] = LG.style_sig(k)
      if k.spec.items ~= nil then sigs[p .. "#items"] = table.concat(LG.sig(k.spec.items)) end
      -- fresh subtree: record every descendant's signature
      local function fresh(e, kk, pp)
        for j, c in ipairs(kk.kids) do
          local ce = e.add(c.spec)
          for name, v in pairs(c.style) do LG.set_style(ce, name, v) end
          sigs[pp .. "/" .. j] = LG.style_sig(c)
          if c.spec.items ~= nil then sigs[pp .. "/" .. j .. "#items"] = table.concat(LG.sig(c.spec.items)) end
          fresh(ce, c, pp .. "/" .. j)
        end
      end
      fresh(el, k, p)
    end
    have = real.children
  end
  for i = #have, #node.kids + 1, -1 do
    if have[i].valid then have[i].destroy() end
  end
end

LG.REQ_EVERY = 180   -- ticks a requests/storage scan is reused by the sub-tabs

function LG.req_cached(nd, net)
  local c = nd.req_c
  if not c or game.tick - c.t > LG.REQ_EVERY then
    local rows, want = LG.requests(net)
    c = { t = game.tick, rows = rows, want = want }
    nd.req_c = c
  end
  return c.rows, c.want
end

function LG.sto_cached(nd, net)
  local c = nd.sto_c
  if not c or game.tick - c.t > LG.REQ_EVERY then
    local _, want = LG.req_cached(nd, net)
    c = { t = game.tick, si = LG.storage_info(net, want) }
    nd.sto_c = c
  end
  return c.si
end

function LG.sub(player, st)
  local view = st.lg_view
  local real = view and view.body
  if not (real and real.valid) then return end
  local rec = LG.rec_el({})
  LG.sub_fill(rec, player, st, view)
  local key = (st.lg_sel or "") .. "|" .. (st.lg_sub or "")
  if view.sub_key ~= key or not view.sub_sigs then
    real.clear()
    view.sub_sigs = {}
    view.sub_key = key
  end
  LG.merge(real, rec, view.sub_sigs)
end

-- Sub-tab layout: four summary tiles, a table on the left (rows can be picked),
-- an explanation column on the right for the picked row.
LG.SUB = { LW = 1010, RW = 600, TILE_W = 395, CACHE = 180 }

-- Sub-tab numbers for one network, reused for 3 s (the tab redraws every second).
-- Kept in storage so every player in a multiplayer game builds the same GUI.
function LG.derived(key, minutes)
  local d = LG.data()
  d.sub = d.sub or {}
  local c = d.sub[key]
  if c and c.min == minutes and game.tick - c.t < LG.SUB.CACHE then return c end
  local trips, covered = LG.trips(key, minutes)
  c = { t = game.tick, min = minutes, trips = trips, covered = covered }
  d.sub[key] = c
  return c
end

-- Clusters (and the routes / production read from them) on top of LG.derived.
function LG.derived_cl(player, net, key, c)
  local cg = LG.chest_groups(player, net, key)
  if c.cg ~= cg.t then
    c.cg, c.routes, c.made, c.types = cg.t, nil, nil, nil
    c.areas, c.area_of = LG.clusters(player, net, key, c.trips, c.covered)
  end
  return c
end


-- Sub-tab list columns at a narrower window: compacted, not scaled. The name column (the
-- first) gives up room first, down to half; only then do the other columns tighten, down to
-- 75%. At the standard width nothing changes. Head and rows get the same widths.
function LG.fit_cols(widths)
  local avail = LG.SUB.LW - 24
  local sum = 0
  for _, w in ipairs(widths) do sum = sum + w end
  local over = sum - avail
  if over <= 0 then return widths end
  local out = {}
  for i, w in ipairs(widths) do out[i] = w end
  local give = math.min(over, math.floor(out[1] * 0.5))
  out[1] = out[1] - give
  over = over - give
  if over > 0 then
    local rest = 0
    for i = 2, #out do rest = rest + out[i] end
    if rest > 0 then
      for i = 2, #out do
        local cut = math.min(math.floor(out[i] * 0.25), math.ceil(over * out[i] / rest))
        out[i] = out[i] - cut
      end
    end
  end
  return out
end

-- Research bonuses for worker robots (speed, cargo, battery) as Bots tiles, with what they
-- work out to for each logistic robot type in the network in the tooltip.
function LG.research_tiles(player, net)
  local f = player.force
  local sp, cargo, bat = 0, 0, 0
  pcall(function() sp = f.worker_robots_speed_modifier or 0 end)
  pcall(function() cargo = f.worker_robots_storage_bonus or 0 end)
  pcall(function() bat = f.worker_robots_battery_modifier or 0 end)
  -- robot types in this network (counted from up to 2000 robots)
  local kinds, order = {}, {}
  pcall(function()
    for i, r in ipairs(net.logistic_robots or {}) do
      if i > 2000 then break end
      if r.valid then
        if not kinds[r.name] then kinds[r.name] = 0; order[#order + 1] = r.name end
        kinds[r.name] = kinds[r.name] + 1
      end
    end
  end)
  table.sort(order, function(a, b) return kinds[a] > kinds[b] end)
  local function per(fn)
    local out = { "" }
    for i, nm in ipairs(order) do
      if i > 4 then break end
      local proto = prototypes.entity[nm]
      if proto then
        -- prototype fields differ between game versions and mods: a value that can't be read
        -- just leaves its line out
        local ok, line = pcall(fn, proto)
        if ok and line then out[#out + 1] = { "", "\n[entity=" .. nm .. "] ", proto.localised_name, ": ", line } end
      end
    end
    return out
  end
  local speed_tip = { "", { "production-plus.lg-r-speed-tip" }, per(function(p)
    local base = (p.speed or 0) * 60
    return string.format("%.1f → %.1f tiles/s", base, base * (1 + sp))
  end) }
  local cargo_tip = { "", { "production-plus.lg-r-cargo-tip" }, per(function(p)
    local base = p.max_payload_size or 1
    return string.format("%d → %d items", base, base + cargo)
  end) }
  local bat_tip = { "", { "production-plus.lg-r-battery-tip" }, per(function(p)
    local e = 0
    if not pcall(function() e = p.max_energy or 0 end) or e <= 0 then
      pcall(function() e = p.electric_energy_source_prototype.buffer_capacity or 0 end)
    end
    if e <= 0 then return nil end
    return string.format("%.2f → %.2f MJ", e / 1e6, e * (1 + bat) / 1e6)
  end) }
  return {
    { { "production-plus.lg-r-speed" }, string.format("+%d%%", math.floor(sp * 100 + 0.5)), nil, speed_tip },
    { { "production-plus.lg-r-cargo" }, { "production-plus.lg-r-cargo-v", cargo }, nil, cargo_tip },
    { { "production-plus.lg-r-battery" }, string.format("+%d%%", math.floor(bat * 100 + 0.5)), nil, bat_tip },
  }
end

function LG.ui(body)
  local u = {}
  function u.tiles(list)
    -- any number of tiles share the width four standard tiles take
    local n = #list
    local tw = math.floor((4 * LG.SUB.TILE_W + 24 - 8 * (n - 1)) / n)
    local t = body.add { type = "table", column_count = n }
    t.style.horizontal_spacing = 8
    t.style.bottom_margin = 8
    for _, x in ipairs(list) do
      local f = t.add { type = "frame", style = "inside_shallow_frame", direction = "vertical", tooltip = x[4] }
      f.style.width = tw
      f.style.padding = { 4, 10, 6, 10 }
      local l = f.add { type = "label", caption = x[1], tooltip = x[4] }
      l.style.font_color = CLR.LABEL
      local v = f.add { type = "label", caption = x[2], tooltip = x[4] }
      v.style.font = "heading-2"
      if x[3] then v.style.font_color = x[3] end
    end
  end
  function u.cols()
    local c = body.add { type = "flow", direction = "horizontal" }
    c.style.horizontal_spacing = 10
    local left = c.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
    left.style.width = LG.SUB.LW
    left.style.padding = 4
    left.style.vertically_stretchable = true
    local right = c.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
    right.style.width = LG.SUB.RW
    right.style.padding = { 6, 10, 8, 10 }
    right.style.vertically_stretchable = true
    return left, right
  end
  -- a header row / a data row: cells = { { caption, width, color }, ... }
  function u.head(parent, cells)
    local f = parent.add { type = "flow", direction = "horizontal" }
    f.style.left_padding = 6
    local ws = {}
    for i, c in ipairs(cells) do ws[i] = c[2] end
    ws = LG.fit_cols(ws)
    for i, c in ipairs(cells) do
      -- every header explains itself: its key + "-tooltip"
      local tip = c[3] or (type(c[1]) == "table" and type(c[1][1]) == "string" and c[1][1] ~= "" and { c[1][1] .. "-tooltip" }) or nil
      local l = f.add { type = "label", style = "caption_label", caption = c[1], tooltip = tip }
      l.style.width = ws[i]
      l.style.font_color = CLR.LABEL
    end
  end
  function u.row(parent, cells, tags, on, tip)
    local fr = parent.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tags, tooltip = tip }
    fr.style.width = LG.SUB.LW - 12
    local f = fr.add { type = "flow", direction = "horizontal", tags = tags }
    f.style.left_padding = 6
    f.style.vertical_align = "center"
    local out = {}
    -- the same compacting as the head (map buttons have no width of their own)
    local ws, idx = {}, {}
    for i, c in ipairs(cells) do
      if not c.button then ws[#ws + 1] = c.bar and c[1] or c[2]; idx[i] = #ws end
    end
    ws = LG.fit_cols(ws)
    for i, c in ipairs(cells) do
      if idx[i] then
        if c.bar then c[1] = ws[idx[i]] else c[2] = ws[idx[i]] end
      end
    end
    for _, c in ipairs(cells) do
      if c.button then
        out[#out + 1] = f.add { type = "sprite-button", style = "mini_button", sprite = "utility/map", tags = c.button,
          tooltip = c.tooltip or { "production-plus.lg-go-tooltip" } }
      elseif c.bar then
        local pb = f.add { type = "progressbar", value = math.max(0, math.min(1, c.bar)), tags = tags, tooltip = c.tooltip or tip }
        pb.style.width = c[1] - 10   -- { bar = fraction, width, colour }
        if c[2] then pb.style.color = c[2] end
      else
        local l = f.add { type = "label", caption = c[1], tags = tags, tooltip = c.tooltip or tip }
        l.style.width = c[2]
        l.style.maximal_width = c[2]
        local col = on and CLR.SELECTED_TEXT or c[3]
        if col then l.style.font_color = col end
        out[#out + 1] = l
      end
    end
    return out
  end
  function u.text(parent, cap, color, top)
    local l = parent.add { type = "label", caption = cap }
    l.style.single_line = false
    l.style.maximal_width = LG.SUB.RW - 24
    if color then l.style.font_color = color end
    if top then l.style.top_margin = top end
    return l
  end
  return u
end

function LG.iname(nm)
  local proto = prototypes.item[nm]
  return { "", "[item=" .. nm .. "] ", proto and proto.localised_name or nm }
end

function LG.dist(e)
  if not (e.sp and e.dp) then return nil end
  return math.sqrt((e.sp.x - e.dp.x) ^ 2 + (e.sp.y - e.dp.y) ^ 2)
end

function LG.place(player, x, y, surface)
  return net_place(player, { cx = x, cy = y, surface = surface.index })
end

-- What the network's traced machines make: per item max rate, and the machine types.
function LG.net_made(player, net, key)
  local c = LG.chest_groups(player, net, key)
  local seen, made, types = {}, {}, {}
  for _, g in ipairs(c.groups) do
    if g.kind == "prov" then
      for _, m in ipairs(g.members) do
        for _, mm in ipairs(m.ms or {}) do
          if not seen[mm.u] then
            seen[mm.u] = true
            for nm, r in pairs(mm.out) do
              made[nm] = (made[nm] or 0) + r
              types[nm] = types[nm] or {}
              local t = types[nm][mm.n] or { n = 0, rate = 0, run = 0 }
              t.n, t.rate, t.run = t.n + 1, t.rate + r, t.run + (mm.run and 1 or 0)
              types[nm][mm.n] = t
            end
          end
        end
      end
    end
  end
  return made, types
end

-- Items used per minute on the planet (production statistics, last 10 minutes).
function LG.used_per_min(force, surface, nm)
  local v = 0
  pcall(function()
    local stats = force.get_item_production_statistics(surface)
    v = stats.get_flow_count { name = nm, category = "output", precision_index = defines.flow_precision_index.ten_minutes, count = true } / 10
  end)
  return v
end

function LG.sub_fill(body, player, st, view)
  local row = view.rows[st.lg_sel]
  local net = row and row.net
  if not (net and net.valid) then return end
  local key = st.lg_sel
  local surface = game.surfaces[view.surface]
  if not surface then return end
  local d = LG.data()
  local nd = d.nets[key] or {}
  local u = LG.ui(body)
  local sub = st.lg_sub or "bots"
  st.lg_pick = st.lg_pick or {}
  local pick = st.lg_pick[sub]
  local function ptags(k, extra)
    local t = { pp = "lg_pick", sub = sub, key = k }
    if extra then for a, b in pairs(extra) do t[a] = b end end
    return t
  end
  local OK, WARN, BAD = LG.DOT[0], LG.DOT[1], LG.DOT[2]
  local minutes = LG.window(st)
  local dc = LG.derived(key, minutes)
  local trips, covered = dc.trips, dc.covered
  local speed = nd.speed or 3

  if sub == "bots" then
    local total = net.all_logistic_robots or 0
    local idle = net.available_logistic_robots or 0
    local busy = total - idle
    local peak = 0
    local ring = d.rec[key] and d.rec[key].ten_minutes
    for _, s in pairs(ring or {}) do if s[2] > 0 then peak = math.max(peak, s[1] / s[2]) end end
    local items, count, distsum = 0, 0, 0
    local per = {}
    for _, e in pairs(trips) do
      local c = e.c or 1
      items, count = items + e.n, count + c
      local dd = LG.dist(e)
      local p = per[e.item] or { n = 0, c = 0, dc = 0, dd = 0 }
      p.n, p.c = p.n + e.n, p.c + c
      if dd then distsum = distsum + dd * c; p.dc = p.dc + c; p.dd = p.dd + dd * c end
      per[e.item] = p
    end
    local ipm = items / covered
    local avg = count > 0 and distsum / count or 0
    u.tiles({
      { { "production-plus.lg-t-bots" }, LG.fmt(total), nil, { "production-plus.lg-t-bots-tooltip" } },
      { { "production-plus.lg-t-busy" }, string.format("%d%% · %d%%", math.floor(busy / math.max(total, 1) * 100 + 0.5), math.floor(peak * 100 + 0.5)), nil, { "production-plus.lg-t-busy-tooltip" } },
      { { "production-plus.lg-t-moved" }, { "production-plus.lg-per-min", LG.fmt(ipm) }, nil, { "production-plus.lg-t-moved-tooltip" } },
      { { "production-plus.lg-t-trip" }, { "production-plus.lg-trip", LG.fmt(avg), string.format("%.0f", avg / speed) }, nil, { "production-plus.lg-t-trip-tooltip" } },
      table.unpack((function() local ok, t = pcall(LG.research_tiles, player, net); return ok and t or {} end)())
    })
    local list, botsum = {}, 0
    for nm, p in pairs(per) do
      local dd = p.dc > 0 and p.dd / p.dc or avg
      local bots = (p.c / covered) * (2 * dd / speed) / 60
      botsum = botsum + bots
      list[#list + 1] = { nm = nm, n = p.n / covered, dd = dd, bots = bots }
    end
    table.sort(list, function(a, b) return a.bots > b.bots end)
    local left, right = u.cols()
    u.head(left, { { { "production-plus.lg-h-busywith" }, 400 }, { { "production-plus.lg-h-bots" }, 200 }, { { "production-plus.lg-h-ipm" }, 180 }, { { "production-plus.lg-h-trip" }, 180 } })
    if #list == 0 then u.text(left, { "production-plus.lg-flow-none" }, CLR.LABEL) end
    if not pick and list[1] then pick = list[1].nm end
    local bcolors = LG.colors(st.lg_items or {})
    for i = 1, math.min(30, #list) do
      local x = list[i]
      local share = botsum > 0 and x.bots / botsum or 0
      u.row(left, { { LG.iname(x.nm), 400, bcolors[x.nm] }, { string.format("%s (%d%%)", LG.fmt(x.bots), math.floor(share * 100 + 0.5)), 200 },
        { { "production-plus.lg-per-min", LG.fmt(x.n) }, 180 }, { { "production-plus.lg-tiles", LG.fmt(x.dd) }, 180 } }, ptags(x.nm), pick == x.nm,
        { st.lg_hl == x.nm and "production-plus.lg-row-hl-on" or "production-plus.lg-row-hl" })
    end
    -- verdict
    if total == 0 then u.text(right, { "production-plus.lg-verdict-none" }, BAD)
    elseif idle / total < 0.05 then u.text(right, { "production-plus.lg-verdict-more", LG.fmt(math.max(10, math.ceil(total * 0.25))) }, BAD)
    elseif peak < 0.4 and total > 50 then u.text(right, { "production-plus.lg-verdict-idle", LG.fmt(idle) }, WARN)
    else u.text(right, { "production-plus.lg-verdict-ok" }, OK) end
    if total > 0 and peak > 0 then
      u.text(right, { "production-plus.lg-headroom", LG.fmt(total * (1 - peak)), LG.fmt(ipm / math.max(peak, 0.01)) }, nil, 4)
    end
    for _, x in ipairs(list) do
      if x.nm == pick then
        local share = botsum > 0 and x.bots / botsum or 0
        u.text(right, { "", LG.iname(x.nm) }, nil, 10)
        u.text(right, { "production-plus.lg-bots-item", LG.fmt(x.bots), math.floor(share * 100 + 0.5), LG.fmt(x.n), LG.fmt(x.dd), string.format("%.0f", x.dd / speed) })
        if share > 0.25 and x.dd > 80 then u.text(right, { "production-plus.lg-bots-closer" }, WARN, 4) end
      end
    end

  elseif sub == "charging" then
    local c = nd.chg_c
    if not c or game.tick - c.t > 120 then
      c = { t = game.tick, ports = {} }
      pcall(function()
        for i, cell in ipairs(net.cells) do
          if i > 3000 then break end
          local o = cell.valid and not cell.mobile and cell.owner
          if o and o.valid then
            local e = 1
            pcall(function() e = o.energy / math.max(o.electric_buffer_size or 1, 1) end)
            local p = o.position
            c.ports[#c.ports + 1] = { x = p.x, y = p.y, q = cell.to_charge_robot_count or 0, c = cell.charging_robot_count or 0, e = e }
          end
        end
      end)
      nd.chg_c = c
    end
    local peakq, low = 0, 0
    local ring = d.rec[key] and d.rec[key].ten_minutes
    for _, s in pairs(ring or {}) do peakq = math.max(peakq, s[3] or 0) end
    for _, p in ipairs(c.ports) do if p.e < 0.5 then low = low + 1 end end
    u.tiles({
      { { "production-plus.lg-t-ports" }, tostring(#c.ports), nil, { "production-plus.lg-t-ports-tooltip" } },
      { { "production-plus.lg-t-charging" }, string.format("%d · %d", nd.c or 0, nd.q or 0), nil, { "production-plus.lg-t-charging-tooltip" } },
      { { "production-plus.lg-t-peakq" }, tostring(peakq), peakq > 20 and WARN or nil, { "production-plus.lg-t-peakq-tooltip" } },
      { { "production-plus.lg-t-lowe" }, tostring(low), low > 0 and WARN or nil, { "production-plus.lg-t-lowe-tooltip" } },
    })
    table.sort(c.ports, function(a, b)
      local sa, sb = a.q * 2 + (a.e < 0.5 and 10 or 0) + a.c, b.q * 2 + (b.e < 0.5 and 10 or 0) + b.c
      if sa ~= sb then return sa > sb end
      return a.e < b.e
    end)
    local left, right = u.cols()
    u.head(left, { { { "production-plus.lg-h-port" }, 300 }, { { "production-plus.lg-h-waiting" }, 160 }, { { "production-plus.lg-h-charging" }, 160 }, { { "production-plus.lg-h-energy" }, 160 } })
    for i = 1, math.min(20, #c.ports) do
      local p = c.ports[i]
      local k = string.format("%d,%d", p.x, p.y)
      u.row(left, { { LG.place(player, p.x, p.y, surface), 300 }, { tostring(p.q), 160, p.q > 10 and BAD or (p.q > 4 and WARN or nil) },
        { tostring(p.c), 160 }, { string.format("%d%%", math.floor(p.e * 100 + 0.5)), 160, p.e < 0.5 and WARN or nil },
        { button = { pp = "lg_go", x = p.x, y = p.y, s = surface.name } } }, ptags(k), pick == k, { "production-plus.lg-row-port" })
    end
    if (nd.q or 0) == 0 then u.text(right, { "production-plus.lg-charge-none" }, OK)
    else u.text(right, { "production-plus.lg-charge-q", tostring(nd.q) }, (nd.q or 0) > math.max(20, #c.ports * 2) and BAD or WARN) end
    if low > 0 then
      local worst = c.ports[1]
      for _, p in ipairs(c.ports) do if p.e < worst.e then worst = p end end
      u.text(right, { "production-plus.lg-charge-low", low, LG.place(player, worst.x, worst.y, surface) }, WARN, 4)
    end
    if c.ports[1] and c.ports[1].q > 4 then
      u.text(right, { "production-plus.lg-charge-hot", LG.place(player, c.ports[1].x, c.ports[1].y, surface) }, nil, 4)
    end

  elseif sub == "flow" then
    LG.derived_cl(player, net, key, dc)
    dc.routes = dc.routes or LG.routes(trips, dc.area_of, covered)
    local routes = dc.routes
    local by, order = {}, {}
    local longest, belts, total = 0, 0, 0
    for _, r in ipairs(routes) do
      local dd, w = 0, 0
      for _, e in ipairs(r.trips) do local x = LG.dist(e); if x then dd = dd + x * (e.c or 1); w = w + (e.c or 1) end end
      r.dd = w > 0 and dd / w or 0
      r.tc = 0
      for _, e in ipairs(r.trips) do r.tc = r.tc + (e.c or 1) end
      total = total + r.rate
      if r.rate > 100 then longest = math.max(longest, r.dd) end
      if r.rate > 600 then belts = belts + 1 end
      local g = by[r.item]
      if not g then g = { item = r.item, routes = {}, rate = 0, dsum = 0, csum = 0 }; by[r.item] = g; order[#order + 1] = g end
      g.routes[#g.routes + 1] = r
      g.rate = g.rate + r.rate
      g.dsum, g.csum = g.dsum + r.dd * r.tc, g.csum + r.tc
    end
    table.sort(order, function(a, b) return a.rate > b.rate end)
    u.tiles({
      { { "production-plus.lg-t-routes" }, tostring(#routes), nil, { "production-plus.lg-t-routes-tooltip" } },
      { { "production-plus.lg-t-moved" }, { "production-plus.lg-per-min", LG.fmt(total) }, nil, { "production-plus.lg-t-moved-tooltip" } },
      { { "production-plus.lg-t-longest" }, { "production-plus.lg-tiles", LG.fmt(longest) }, nil, { "production-plus.lg-t-longest-tooltip" } },
      { { "production-plus.lg-t-belts" }, tostring(belts), belts > 0 and WARN or nil, { "production-plus.lg-t-belts-tooltip" } },
    })
    local left, right = u.cols()
    if #routes == 0 then u.text(left, { "production-plus.lg-flow-none" }, CLR.LABEL) end
    if minutes == 60 and st.scale ~= "one_hour" then u.text(left, { "production-plus.lg-flow-hour" }, CLR.LABEL) end
    st.lg_open = st.lg_open or {}
    if not pick and order[1] then pick = order[1].item end
    u.head(left, { { { "production-plus.lg-h-item" }, 520 }, { { "production-plus.lg-h-routes" }, 110 }, { { "production-plus.lg-h-total" }, 150 }, { { "production-plus.lg-h-dist" }, 170 } })
    local colors = LG.colors(st.lg_items or {})
    for i = 1, math.min(25, #order) do
      local g = order[i]
      local open = st.lg_open[g.item]
      u.row(left, { { { "", open and "▾ " or "▸ ", LG.iname(g.item) }, 520, colors[g.item] }, { tostring(#g.routes), 110 },
        { { "production-plus.lg-per-min", LG.fmt(g.rate) }, 150 }, { { "production-plus.lg-tiles", LG.fmt(g.csum > 0 and g.dsum / g.csum or 0) }, 170 } },
        ptags(g.item, { toggle = true }), pick == g.item, { "production-plus.lg-row-flow" })
      if open then
        for _, r in ipairs(g.routes) do
          local fx, fy = (r.from.x1 + r.from.x2) / 2, (r.from.y1 + r.from.y2) / 2
          local tx, ty = (r.to.x1 + r.to.x2) / 2, (r.to.y1 + r.to.y2) / 2
          u.row(left, { { { "", "      ", r.from.name, " (", LG.place(player, fx, fy, surface), ")  →  ", r.to.name, " (", LG.place(player, tx, ty, surface), ")" }, 630, CLR.LABEL,
              tooltip = { "", r.from.name, " (", LG.place(player, fx, fy, surface), ")\n→ ", r.to.name, " (", LG.place(player, tx, ty, surface), ")" } },
            { { "production-plus.lg-per-min", LG.fmt(r.rate) }, 150 }, { { "production-plus.lg-tiles", LG.fmt(r.dd) }, 170 },
            { button = { pp = "lg_route", rk = r.from.key .. ">" .. r.to.key .. ">" .. r.item, s = view.surface }, tooltip = { "production-plus.lg-route-tooltip" } } },
            ptags(g.item), false)
        end
      end
    end
    for _, g in ipairs(order) do
      if g.item == pick then
        local dd = g.csum > 0 and g.dsum / g.csum or 0
        local bots = (g.csum / covered) * (2 * dd / speed) / 60
        local over = 0
        for _, r in ipairs(g.routes) do if r.rate > 600 then over = over + 1 end end
        u.text(right, { "", LG.iname(g.item) })
        u.text(right, { "production-plus.lg-flow-item", #g.routes, LG.fmt(g.rate), LG.fmt(bots), LG.fmt(dd) }, nil, 4)
        if over > 0 then u.text(right, { "production-plus.lg-flow-belt", over }, WARN, 4) end
        local top = g.routes[1]
        if top then
          local b = right.add { type = "button", caption = { "production-plus.lg-flow-open" },
            tags = { pp = "lg_route", rk = top.from.key .. ">" .. top.to.key .. ">" .. top.item, s = view.surface } }
          b.style.top_margin = 8
        end
      end
    end

  elseif sub == "requests" then
    local rows = LG.req_cached(nd, net)
    LG.derived_cl(player, net, key, dc)
    local area_of = dc.area_of
    local delivered = {}
    for _, e in pairs(trips) do
      local a = area_of[e.dst]
      if a and a.kind == "req" then delivered[e.item] = (delivered[e.item] or 0) + e.n / covered end
    end
    if not dc.made then dc.made, dc.types = LG.net_made(player, net, key) end
    local made, types = dc.made, dc.types
    local shortn, miss, inc = 0, 0, 0
    local causes = {}
    for _, r in ipairs(rows) do
      shortn, miss, inc = shortn + r.n, miss + r.miss, inc + (r.inc or 0)
      r.del = delivered[r.name] or 0
      r.made = made[r.name] or 0
      if r.avail >= r.miss then r.cause = "bots"
      elseif r.made <= 0 then r.cause = r.del > 0 and "storage" or "none"
      else r.cause = "prod" end
      causes[r.cause] = (causes[r.cause] or 0) + r.miss
    end
    local main, mv = nil, 0
    for c, v in pairs(causes) do if v > mv then main, mv = c, v end end
    local CC = { bots = WARN, storage = WARN, none = BAD, prod = BAD }
    u.tiles({
      { { "production-plus.lg-t-short" }, LG.fmt(shortn), shortn > 0 and BAD or OK, { "production-plus.lg-t-short-tooltip" } },
      { { "production-plus.lg-t-missing" }, LG.fmt(miss), nil, { "production-plus.lg-t-missing-tooltip" } },
      { { "production-plus.lg-t-incoming" }, LG.fmt(inc), nil, { "production-plus.lg-t-incoming-tooltip" } },
      { { "production-plus.lg-t-cause" }, main and { "production-plus.lg-cause-" .. main } or { "production-plus.lg-req-ok" }, main and CC[main] or OK, { "production-plus.lg-t-cause-tooltip" } },
    })
    local left, right = u.cols()
    if #rows == 0 then u.text(left, { "production-plus.lg-req-none" }, OK) end
    if not pick and rows[1] then pick = rows[1].name end
    u.head(left, { { { "production-plus.lg-h-item" }, 330 }, { { "production-plus.lg-req-missing" }, 120 }, { { "production-plus.lg-h-delivered" }, 160 },
      { { "production-plus.lg-h-made" }, 160 }, { { "production-plus.lg-h-cause" }, 200 } })
    for i = 1, math.min(40, #rows) do
      local r = rows[i]
      u.row(left, { { LG.iname(r.name), 330 }, { LG.fmt(r.miss), 120 }, { { "production-plus.lg-per-min", LG.fmt(r.del) }, 160 },
        { r.made > 0 and { "production-plus.lg-per-min", LG.fmt(r.made) } or "—", 160 },
        { { "production-plus.lg-cause-" .. r.cause }, 200, CC[r.cause], tooltip = { "production-plus.lg-cause-" .. r.cause .. "-long" } } },
        ptags(r.name), pick == r.name, { "production-plus.lg-row-req" })
    end
    for _, r in ipairs(rows) do
      if r.name == pick then
        local used = LG.used_per_min(player.force, surface, r.name)
        u.text(right, { "production-plus.lg-req-head", LG.iname(r.name), r.n })
        u.text(right, { "production-plus.lg-req-rates", LG.fmt(used), r.made > 0 and LG.fmt(r.made) or "—", LG.fmt(r.del) }, CLR.LABEL, 4)
        u.text(right, { "production-plus.lg-cause-" .. r.cause .. "-long" }, CC[r.cause], 8)
        -- what to build: the machine that makes it here, and how many more
        local best, bn = nil, -1
        for name, t in pairs(types[r.name] or {}) do if t.n > bn then best, bn = name, t.n end end
        if r.cause == "prod" and best then
          local t = types[r.name][best]
          local per = t.rate / math.max(t.n, 1)
          local gap = used - r.made
          if gap > 0 and per > 0 then
            u.text(right, { "production-plus.lg-req-add", math.ceil(gap / per), "[entity=" .. best .. "]", prototypes.entity[best] and prototypes.entity[best].localised_name or best, LG.fmt(per) }, nil, 4)
          elseif t.run < t.n * 0.7 then
            u.text(right, { "production-plus.lg-req-idle", t.n, "[entity=" .. best .. "]", prototypes.entity[best] and prototypes.entity[best].localised_name or best, t.n - t.run }, nil, 4)
          else
            u.text(right, { "production-plus.lg-req-refill", LG.fmt(r.made), LG.fmt(used) }, nil, 4)
          end
        elseif r.cause == "bots" then
          u.text(right, { "production-plus.lg-req-bots", LG.fmt(r.avail) }, nil, 4)
        end
        -- requester groups waiting for it
        local c = LG.chest_groups(player, net, key)
        local shown = 0
        for _, g in ipairs(c.groups) do
          if g.kind == "req" and shown < 6 then
            local w, h = 0, 0
            for _, m in ipairs(g.members) do if m.want[r.name] then w = w + m.want[r.name]; h = h + math.min(m.have[r.name] or 0, m.want[r.name]) end end
            if w > 0 and h / w < 0.9 then
              if shown == 0 then u.text(right, { "production-plus.lg-req-groups" }, CLR.LABEL, 10) end
              shown = shown + 1
              local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
              for _, m in ipairs(g.members) do x1, y1, x2, y2 = math.min(x1, m.x), math.min(y1, m.y), math.max(x2, m.x), math.max(y2, m.y) end
              local fl = right.add { type = "flow", direction = "horizontal" }
              fl.style.vertical_align = "center"
              fl.add { type = "label", caption = { "production-plus.lg-req-group", #g.members, LG.place(player, (x1 + x2) / 2, (y1 + y2) / 2, surface), math.floor(h / w * 100 + 0.5) } }
              fl.add { type = "sprite-button", style = "mini_button", sprite = "utility/map", tags = { pp = "lg_go", x = (x1 + x2) / 2, y = (y1 + y2) / 2, s = surface.name },
                tooltip = { "production-plus.lg-go-tooltip" } }
            end
          end
        end
      end
    end

  elseif sub == "storage" then
    local c = nd.sto2_c
    if not c or game.tick - c.t > 180 then
      c = { t = game.tick, chests = {}, set = {} }
      pcall(function()
        for i, pt in ipairs(net.storage_points) do
          if i > 3000 then break end
          local o = pt.owner
          local inv = o and o.valid and o.get_inventory(defines.inventory.chest)
          if inv then
            local top, tv = nil, 0
            local items = {}
            for _, it in ipairs(inv.get_contents()) do
              items[it.name] = (items[it.name] or 0) + it.count
              if it.count > tv then top, tv = it.name, it.count end
            end
            local p = o.position
            c.set[o.unit_number] = true
            c.chests[#c.chests + 1] = { x = p.x, y = p.y, fill = #inv > 0 and (#inv - inv.count_empty_stacks()) / #inv or 0, top = top, tv = tv, items = items }
          end
        end
      end)
      nd.sto2_c = c
    end
    local si = LG.sto_cached(nd, net)
    local full = si.slots > 0 and si.used / si.slots or 0
    local trash = 0
    for _, e in pairs(trips) do if c.set[e.dst] then trash = trash + e.n end end
    u.tiles({
      { { "production-plus.lg-t-storage" }, tostring(si.chests), si.chests == 0 and BAD or nil, { "production-plus.lg-t-storage-tooltip" } },
      { { "production-plus.lg-t-full" }, string.format("%d%%", math.floor(full * 100 + 0.5)), full > 0.95 and BAD or (full > 0.8 and WARN or nil), { "production-plus.lg-t-full-tooltip" } },
      { { "production-plus.lg-t-junk" }, tostring(#si.junk), #si.junk > 0 and WARN or nil, { "production-plus.lg-t-junk-tooltip" } },
      { { "production-plus.lg-t-trash" }, { "production-plus.lg-per-min", LG.fmt(trash / covered) }, nil, { "production-plus.lg-t-trash-tooltip" } },
    })
    table.sort(c.chests, function(a, b) return a.fill > b.fill end)
    local left, right = u.cols()
    u.head(left, { { { "production-plus.lg-h-chest" }, 260 }, { { "production-plus.lg-h-fill" }, 260 }, { { "production-plus.lg-h-holds" }, 380 } })
    for i = 1, math.min(30, #c.chests) do
      local ch = c.chests[i]
      u.row(left, { { LG.place(player, ch.x, ch.y, surface), 260 }, { bar = ch.fill, 200, ch.fill > 0.95 and BAD or (ch.fill > 0.8 and WARN or OK) },
        { string.format("%d%%", math.floor(ch.fill * 100 + 0.5)), 60 },
        { ch.top and { "", LG.iname(ch.top), " ", LG.fmt(ch.tv) } or "—", 380 },
        { button = { pp = "lg_go", x = ch.x, y = ch.y, s = surface.name } } }, nil, false, { "production-plus.lg-row-chest" })
    end
    u.text(right, { "production-plus.lg-sto-junk" }, WARN)
    if not pick and si.junk[1] then pick = si.junk[1].name end
    local jt = right.add { type = "flow", direction = "vertical" }
    for i = 1, math.min(14, #si.junk) do
      local j = si.junk[i]
      local fr = jt.add { type = "frame", style = pick == j.name and "pp_cell_selected" or "pp_row", tags = ptags(j.name) }
      fr.style.width = LG.SUB.RW - 24
      local l = fr.add { type = "label", caption = { "", LG.iname(j.name), "  ×", LG.fmt(j.n) }, tags = ptags(j.name) }
      l.style.left_padding = 6
      if pick == j.name then l.style.font_color = CLR.SELECTED_TEXT end
    end
    if pick then
      local where = {}
      for _, ch in ipairs(c.chests) do if ch.items[pick] then where[#where + 1] = ch end end
      if #where > 0 then
        u.text(right, { "production-plus.lg-sto-where", LG.iname(pick), #where }, CLR.LABEL, 8)
        for i = 1, math.min(5, #where) do
          local ch = where[i]
          local fl = right.add { type = "flow", direction = "horizontal" }
          fl.style.vertical_align = "center"
          fl.add { type = "label", caption = { "", LG.place(player, ch.x, ch.y, surface), " · ", LG.fmt(ch.items[pick]) } }
          fl.add { type = "sprite-button", style = "mini_button", sprite = "utility/map", tags = { pp = "lg_go", x = ch.x, y = ch.y, s = surface.name },
            tooltip = { "production-plus.lg-go-tooltip" } }
        end
      end
    end
  end
end

-- Map button on a network: open the map over the whole network.
function LG.map(player, st, key)
  local row = st.lg_view and st.lg_view.rows[key]
  local net = row and row.net
  if not (net and net.valid) then return end
  local _, _, box = LG.center(net)
  local surface = game.surfaces[st.lg_view.surface]
  PT.focus(player, surface, box[1] - 30, box[2] - 30, box[3] + 30, box[4] + 30, 0)
end

-- Centre the map view on (x, y) at the zoom the player has now (switching the view resets it).
function LG.go_keep_zoom(player, x, y, sname)
  local z
  pcall(function() if player.controller_type == defines.controllers.remote then z = player.zoom end end)
  LG.go(player, x, y, sname)
  if z then GB.ZL.zoom(player, z) end
end

function LG.go(player, x, y, sname)
  local surface = game.surfaces[sname]
  if not surface then return end
  pcall(function() player.set_controller { type = defines.controllers.remote, position = { x, y }, surface = surface } end)
end

---------------------------------------------------------------------------
-- Traffic overlay: chest-cluster areas, item-coloured trunks between them
-- (thickness = items/min), with feeders and fan-outs to the chests on selection.
---------------------------------------------------------------------------
LG.TR = { TOP = 20, ANIM_TOP = 10, QUIET = 10, EVERY = 300, ROWS = 40, ZOOM = 0.18,
  GAP = 0.8,          -- tiles between parallel lanes of one cluster pair
  DOT_GAP = 6,        -- tiles between moving dots
  ANIM_EVERY = 2,     -- ticks between dot moves (30 a second)
  ANIM_PAD = 8,       -- tiles beyond the screen edge still moved
  ANIM_MAX = 600,     -- moving dots at most
  COMB_MAX = 60,      -- chests drawn per comb
  BG = { 0.1, 0.09, 0.08 } }
-- line weights by items/min: px width (32 px = 1 tile), dot speed in tiles/s
LG.TR.TIERS = { { min = 0, w = 20, speed = 4 }, { min = 300, w = 40, speed = 8 }, { min = 2000, w = 64, speed = 14 } }

function LG.tr_tier(rate)
  local t = LG.TR.TIERS
  for i = #t, 1, -1 do if rate >= t[i].min then return i end end
  return 1
end

function LG.tr_build(player, st, surface)
  local sc = (type(st.scales) == "table" and st.scales.logistics) or "ten_minutes"
  local minutes = LG.window({ scale = sc })
  local areas, routes, items = {}, {}, {}
  for _, net in ipairs(LG.networks(player.force, surface)) do
    local key = LG.key(surface.name, net)
    local trips, covered = LG.trips(key, minutes)
    local a, area_of = LG.clusters(player, net, key, trips, covered)
    for _, x in ipairs(a) do areas[#areas + 1] = x end
    for _, r in ipairs(LG.routes(trips, area_of, covered)) do
      r.key = r.from.key .. ">" .. r.to.key .. ">" .. r.item
      routes[#routes + 1] = r
      items[r.item] = (items[r.item] or 0) + r.rate
    end
  end
  table.sort(routes, function(a, b) return a.rate > b.rate end)
  -- colours: the Flow sub-tab's (the selected network's graph) first, then the planet's busiest
  local order, used = {}, {}
  for _, nm in ipairs(st.lg_items or {}) do order[#order + 1] = nm; used[nm] = true end
  local il = {}
  for nm, v in pairs(items) do if not used[nm] then il[#il + 1] = { nm, v } end end
  table.sort(il, function(a, b) return a[2] > b[2] end)
  for _, x in ipairs(il) do order[#order + 1] = x[1] end
  local colors = LG.colors(order)
  -- lanes: every item between two clusters gets its own straight lane, side by side,
  -- ending in a port dot on each box's border
  local pairs_of, pair_list = {}, {}
  for _, r in ipairs(routes) do
    r.tier = LG.tr_tier(r.rate)
    r.w = LG.TR.TIERS[r.tier].w
    r.color = colors[r.item] or LG.OTHER
    local pk = r.from.key .. ">" .. r.to.key
    local g = pairs_of[pk]
    if not g then g = {}; pairs_of[pk] = g; pair_list[#pair_list + 1] = g end
    g[#g + 1] = r
  end
  local function edge(cx, cy, hw, hh, ux, uy)
    local k = math.min(hw / math.max(math.abs(ux), 1e-6), hh / math.max(math.abs(uy), 1e-6))
    return cx + ux * k, cy + uy * k
  end
  for _, g in ipairs(pair_list) do
    local a, b = g[1].from, g[1].to
    local ax, ay = (a.x1 + a.x2) / 2, (a.y1 + a.y2) / 2
    local bx, by = (b.x1 + b.x2) / 2, (b.y1 + b.y2) / 2
    local dx, dy = bx - ax, by - ay
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then len, dx, dy = 0.01, 0.01, 0 end
    local ux, uy = dx / len, dy / len
    local nx, ny = -uy, ux
    local px, py = edge(ax, ay, (a.x2 - a.x1) / 2, (a.y2 - a.y1) / 2, ux, uy)
    local qx, qy = edge(bx, by, (b.x2 - b.x1) / 2, (b.y2 - b.y1) / 2, -ux, -uy)
    local total = 0
    for i, r in ipairs(g) do total = total + r.w / 32 + (i > 1 and LG.TR.GAP or 0) end
    local at = -total / 2
    for _, r in ipairs(g) do
      local off = at + r.w / 64
      at = at + r.w / 32 + LG.TR.GAP
      r.p1 = { px + nx * off, py + ny * off }
      r.p2 = { qx + nx * off, qy + ny * off }
    end
  end
  return { areas = areas, routes = routes, minutes = minutes, sc = sc, t = game.tick, colors = colors }
end

function LG.tr_clear(st)
  EV.kill(st.tr_draw)
  EV.kill(st.tr_label)
  st.tr_draw, st.tr_label, st.tr_anim, st.tr_groups = nil, nil, nil, nil
end

function LG.tr_finish(player, st)
  if not st then return end
  st.tr_out = nil
  LG.tr_clear(st)
  if player and player.valid then LG.tr_lock_release(player, st) end
  local had = st.tr_map
  st.tr_map = nil
  if had and player then EV.panel_close(player, st) end
  if storage.tr_players and player then storage.tr_players[player.index] = nil end
  if storage.lg_watch and player then storage.lg_watch[-player.index] = nil end
  if player and player.valid then GR.ov_refresh(player) end
end

-- Which routes / chests the current selection involves.
function LG.tr_involved(m, r)
  local s = m.sel
  if not s then return false end
  if s.t == "route" then return r.key == s.key end
  if s.t == "area" then return r.from.key == s.key or r.to.key == s.key end
  if s.t == "chest" then
    for _, e in ipairs(r.trips) do if e.src == s.un or e.dst == s.un then return true end end
  end
  return false
end

-- Keep after closing the map: the overlay is on and the player is out of the map.
function LG.tr_away(player, st)
  if not (st and st.tr_keep and st.tr_map and player and player.valid) then return false end
  local away = false
  pcall(function() away = player.controller_type ~= defines.controllers.remote end)
  return away
end

-- Kept on outside the map, on another planet: start over there.
function LG.tr_resurface(player, st)
  local m = st.tr_map
  LG.tr_clear(st)
  m.surface, m.sel = player.surface.name, nil
  m.data = LG.tr_build(player, st, player.surface)
  st.tr_rm_now = nil
  LG.tr_draw(player, st)
  st.tr_rm_now = LG.tr_rm(player, st)
end

-- Map closed with Keep on: drawings move to the world view, panels close, clicks go to the game.
function LG.tr_leave(player, st)
  st.tr_out = true
  LG.tr_lock_release(player, st)
  EV.panel_close(player, st)
  if player.surface.name ~= st.tr_map.surface then LG.tr_resurface(player, st) end
  LG.tr_follow_view(player, st)
  GR.ov_refresh(player)
end

-- Map opened again: back to the map drawing, panels and options as before.
function LG.tr_back(player, st)
  st.tr_out = nil
  if player.surface.name ~= st.tr_map.surface then LG.tr_resurface(player, st) end
  LG.tr_lock_apply(player, st)
  LG.tr_follow_view(player, st)
  LG.tr_panel(player, st)
  GR.ov_refresh(player)
end

-- Where the overlay draws: the map drawing only, or (Show in world view on) whichever
-- view the player is in right now.
function LG.tr_rm(player, st)
  if LG.tr_away(player, st) then return "game" end
  if not st.tr_world then return "chart" end
  local mode
  pcall(function() mode = player.render_mode end)
  if mode == defines.render_mode.chart then return "chart" end
  return "game"
end

-- Show in world view: move the drawings when the view switches (no redraw).
function LG.tr_follow_view(player, st)
  local want = LG.tr_rm(player, st)
  if st.tr_rm_now == want then return end
  st.tr_rm_now = want
  if st.tr_groups then st.tr_groups_rm = want end
  for _, list in ipairs({ st.tr_draw or {}, st.tr_label or {} }) do
    for _, o in ipairs(list) do
      if o.valid then pcall(function() o.render_mode = want end) end
    end
  end
end

-- Stay in map view: remote view keeps the map drawing however close you zoom.
-- The player's own limits are saved first and put back afterwards.
LG.TR_LOCK_ZOOM = 4   -- fallback when the closest zoom can't be read
function LG.tr_lock_apply(player, st)
  if not (st.tr_lock and st.tr_map) then return end
  st.tr_lim_saved = true
  -- Only the switch point moves, to the closest zoom allowed: the map drawing stays down
  -- to the last zoom step. (Pushing it past the closest zoom makes every drag flip to
  -- the world view.) Everything else stays at the engine's defaults.
  pcall(function()
    player.set_zoom_limits(defines.controllers.remote, {})
    local closest
    if player.controller_type == defines.controllers.remote then
      local lim = player.zoom_limits
      closest = lim and lim.closest
    end
    player.set_zoom_limits(defines.controllers.remote, { furthest_game_view = closest or { zoom = LG.TR_LOCK_ZOOM } })
  end)
end

function LG.tr_lock_release(player, st)
  if not st.tr_lim_saved then return end
  st.tr_lim_saved = nil
  -- back to the engine's defaults for remote view
  pcall(function() player.set_zoom_limits(defines.controllers.remote, {}) end)
end

LG.CL_STATE = { [0] = { 0.45, 0.75, 0.35 }, [1] = { 0.88, 0.63, 0.19 }, [2] = { 0.9, 0.31, 0.25 } }

-- Premultiplied colour at alpha a.
function LG.tr_rgba(c, a)
  local r, g, b = c.r or c[1], c.g or c[2], c.b or c[3]
  return { r = r * a, g = g * a, b = b * a, a = a }
end

-- Short string for a value (numbers rounded to 0.01), used to tell whether a drawing changed.
function LG.sig(v, out)
  out = out or {}
  local t = type(v)
  if t == "number" then out[#out + 1] = string.format("%.2f", v)
  elseif t == "table" then
    out[#out + 1] = "{"
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
    for _, k in ipairs(keys) do out[#out + 1] = tostring(k) .. "="; LG.sig(v[k], out) end
    out[#out + 1] = "}"
  else out[#out + 1] = tostring(v) end
  out[#out + 1] = ","
  return out
end

-- Draws in groups (a box, a route with its combs, a fill bar). On a refresh a group whose
-- inputs are unchanged keeps its drawings (and its moving dots); only the others are redrawn.
-- Later groups are then brought to the front so the stacking matches a full redraw.
function LG.tr_draw(player, st)
  EV.kill(st.tr_label)
  st.tr_label = nil
  local m = st.tr_map
  local surface = m and game.surfaces[m.surface]
  if not (m and surface and m.data) then
    EV.kill(st.tr_draw)
    st.tr_draw, st.tr_groups, st.tr_anim = nil, nil, nil
    return
  end
  local T = LG.TR
  local rm = LG.tr_rm(player, st)
  local old = st.tr_groups or {}
  if st.tr_groups_rm ~= rm or not st.tr_groups then
    EV.kill(st.tr_draw)
    old = {}
  end
  local new, order = {}, {}
  local anim = { segs = {}, dots = 0 }
  st.tr_anim = anim
  local cur
  local function add(fn, args)
    args.surface, args.players, args.render_mode = surface, { player }, rm
    local ok, o = pcall(fn, args)
    if ok then cur.objs[#cur.objs + 1] = o end
    return ok and o or nil
  end
  local function group(gk, inputs, draw)
    while new[gk] do gk = gk .. "'" end
    local sg = table.concat(LG.sig(inputs))
    local g = old[gk]
    old[gk] = nil
    if g and g.sig == sg then
      g.kept = true
      anim.dots = anim.dots + g.dots
    else
      if g then EV.kill(g.objs) end
      g = { sig = sg, objs = {}, segs = {}, dots = 0 }
      cur = g
      draw()
      cur = nil
    end
    new[gk] = g
    order[#order + 1] = g
  end
  -- a moving-dot track from (x1, y1) to (x2, y2)
  local function track(x1, y1, x2, y2, speed, radius, color)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.5 or anim.dots >= T.ANIM_MAX then return end
    local n = math.max(1, math.floor(len / T.DOT_GAP))
    n = math.min(n, T.ANIM_MAX - anim.dots)
    local seg = { x = x1, y = y1, ux = dx / len, uy = dy / len, len = len, sp = len / n, speed = speed, objs = {} }
    for k = 1, n do
      local o = add(rendering.draw_circle, { color = color, radius = radius, filled = true, target = { x1, y1 } })
      if o then seg.objs[#seg.objs + 1] = o end
    end
    anim.dots = anim.dots + n
    cur.dots = cur.dots + n
    cur.segs[#cur.segs + 1] = seg
  end
  local function port(x, y, radius, color)
    add(rendering.draw_circle, { color = T.BG, radius = radius, filled = true, target = { x, y } })
    add(rendering.draw_circle, { color = color, radius = radius, width = math.max(6, radius * 12), filled = false, target = { x, y } })
  end
  -- comb inside a cluster: spine along the box's long side, a stub to every chest.
  -- out = items leave the port towards the chests (requesters); else they come in.
  local function comb(a, px, py, pts, color, w, speed, out_dir)
    if #pts == 0 then return end
    local horiz = (a.x2 - a.x1) >= (a.y2 - a.y1)
    local lo, hi = math.huge, -math.huge
    for _, p in ipairs(pts) do
      local v = horiz and p.x or p.y
      lo, hi = math.min(lo, v), math.max(hi, v)
    end
    local sy = horiz and (a.y1 + a.y2) / 2 or (a.x1 + a.x2) / 2   -- spine's fixed coordinate
    local pv = math.max(lo, math.min(hi, horiz and px or py))     -- where the connector meets it
    local function P(along, across) if horiz then return along, across else return across, along end end
    -- as heavy as the trunk, with a dark casing so it reads as an overlay and not as
    -- the map's own power lines
    local cw = w
    local sw = math.max(20, w * 0.6)
    local jx, jy = P(pv, sy)
    local s1x, s1y = P(lo, sy)
    local s2x, s2y = P(hi, sy)
    local dot_c = { 0.95, 0.95, 0.95 }
    local stubs = {}
    for i, p in ipairs(pts) do
      if i > T.COMB_MAX then break end
      local bx, by = P(horiz and p.x or p.y, sy)
      stubs[#stubs + 1] = { bx, by, p.x, p.y }
    end
    -- casings first, then colour on top, so crossings stay clean
    add(rendering.draw_line, { color = T.BG, width = cw + 14, from = { px, py }, to = { jx, jy } })
    add(rendering.draw_line, { color = T.BG, width = cw + 14, from = { s1x, s1y }, to = { s2x, s2y } })
    for _, t in ipairs(stubs) do
      add(rendering.draw_line, { color = T.BG, width = sw + 14, from = { t[1], t[2] }, to = { t[3], t[4] } })
      add(rendering.draw_circle, { color = T.BG, radius = 1.0, filled = true, target = { t[3], t[4] } })
    end
    add(rendering.draw_line, { color = color, width = cw, from = { px, py }, to = { jx, jy } })
    add(rendering.draw_line, { color = color, width = cw, from = { s1x, s1y }, to = { s2x, s2y } })
    for _, t in ipairs(stubs) do
      add(rendering.draw_line, { color = color, width = sw, from = { t[1], t[2] }, to = { t[3], t[4] } })
      add(rendering.draw_circle, { color = color, radius = 0.75, filled = true, target = { t[3], t[4] } })
    end
    if out_dir then
      track(px, py, jx, jy, speed, 0.3, dot_c)
      track(jx, jy, s1x, s1y, speed, 0.3, dot_c); track(jx, jy, s2x, s2y, speed, 0.3, dot_c)
      for _, t in ipairs(stubs) do track(t[1], t[2], t[3], t[4], speed, 0.22, dot_c) end
    else
      track(jx, jy, px, py, speed, 0.3, dot_c)
      track(s1x, s1y, jx, jy, speed, 0.3, dot_c); track(s2x, s2y, jx, jy, speed, 0.3, dot_c)
      for _, t in ipairs(stubs) do track(t[3], t[4], t[1], t[2], speed, 0.22, dot_c) end
    end
  end

  local data, s = m.data, m.sel
  local sel_a = LG.tr_sel_area(m)
  local pick = s and s.t == "chest" and s.un or nil
  -- cluster boxes (outline and name); with one chest picked its box steps back
  for _, a in ipairs(data.areas) do
    local on = sel_a == a
    local dim = on and pick ~= nil
    group("a:" .. a.key, { a.x1, a.y1, a.x2, a.y2, a.name, a.kind, a.state or 0, on or false, dim or false }, function()
      local st_c = a.kind == "req" and LG.CL_STATE[a.state or 0] or nil
      local edge = dim and LG.tr_rgba(GR.YELLOW, 0.45) or on and GR.YELLOW or (st_c and a.state > 0 and st_c) or { 0.6, 0.6, 0.6 }
      local ew = dim and 6 or on and 12 or ((a.state or 0) > 0 and 8 or 4)
      if a.kind == "req" and a.state == 2 and not on then
        -- nothing arriving: dashed red outline
        local c = { { a.x1, a.y1 }, { a.x2, a.y1 }, { a.x2, a.y2 }, { a.x1, a.y2 } }
        for i = 1, 4 do
          add(rendering.draw_line, { color = edge, width = ew, from = c[i], to = c[i % 4 + 1], dash_length = 1.5, gap_length = 1 })
        end
      else
        add(rendering.draw_rectangle, { color = edge, width = ew, filled = false, left_top = { a.x1, a.y1 }, right_bottom = { a.x2, a.y2 } })
      end
      add(rendering.draw_text, { text = a.name, color = dim and LG.tr_rgba(GR.YELLOW, 0.6) or on and GR.YELLOW or (st_c and a.state > 0 and st_c or { 0.85, 0.85, 0.85 }),
        target = { a.x1, a.y1 - 3 }, scale = 2, scale_with_zoom = true, use_rich_text = true })
    end)
  end
  -- quiet routes first so the selected ones draw on top
  local full, labels = {}, {}
  for i, r in ipairs(data.routes) do
    local inv = LG.tr_involved(m, r)
    if s and not inv then
      if i <= T.QUIET then
        group("r:" .. r.key, { "q", r.p1, r.p2, r.w, r.color }, function()
          local c = LG.tr_rgba(r.color, 0.4)
          add(rendering.draw_line, { color = c, width = math.min(r.w, 16), from = r.p1, to = r.p2 })
          port(r.p1[1], r.p1[2], 0.4, c); port(r.p2[1], r.p2[2], 0.4, c)
        end)
      end
    elseif inv or i <= T.TOP then
      full[#full + 1] = { r = r, i = i, inv = inv }
    end
  end
  for _, f in ipairs(full) do
    local r = f.r
    local rad = r.w / 64
    local tier = LG.TR.TIERS[r.tier]
    local src, dst = {}, {}
    if f.inv then
      local seen_s, seen_d = {}, {}
      for _, e in ipairs(r.trips) do
        if not (s.t == "chest" and e.src ~= s.un and e.dst ~= s.un) then
          if e.sp and e.src and not seen_s[e.src] then seen_s[e.src] = true; src[#src + 1] = e.sp end
          if e.dp and not seen_d[e.dst] then seen_d[e.dst] = true; dst[#dst + 1] = e.dp end
        end
      end
      if #labels < 3 then labels[#labels + 1] = r end
    end
    local moving = f.inv or f.i <= T.ANIM_TOP
    local inputs = { "f", r.p1, r.p2, r.w, r.color, r.tier, f.inv or false, moving or false }
    if f.inv then
      inputs[#inputs + 1] = { r.from.x1, r.from.y1, r.from.x2, r.from.y2, r.to.x1, r.to.y1, r.to.x2, r.to.y2 }
      inputs[#inputs + 1] = src
      inputs[#inputs + 1] = dst
    end
    group("r:" .. r.key, inputs, function()
      add(rendering.draw_line, { color = r.color, width = r.w, from = r.p1, to = r.p2 })
      if f.inv then
        comb(r.from, r.p1[1], r.p1[2], src, r.color, r.w, tier.speed * 0.6, false)
        comb(r.to, r.p2[1], r.p2[2], dst, r.color, r.w, tier.speed * 0.6, true)
      end
      if moving then
        track(r.p1[1], r.p1[2], r.p2[1], r.p2[2], tier.speed, math.max(0.2, rad * 0.45), T.BG)
      end
      port(r.p1[1], r.p1[2], rad + 0.35, r.color)
      port(r.p2[1], r.p2[2], rad + 0.35, r.color)
    end)
  end
  -- belts: the selected provider area's (or chest's) traced belts in its item's colour, with a
  -- red cross where a trace stopped; belts marked with the Belt walk tool always, in cyan
  local sel_area
  if s and s.t == "area" then
    for _, a in ipairs(data.areas) do if a.key == s.key then sel_area = a break end end
  end
  local tl, stops, vias = {}, {}, {}
  local tcol
  if sel_area and sel_area.kind ~= "req" then
    tcol = (data.colors and sel_area.main and data.colors[sel_area.main]) or LG.OTHER
    -- chests of one area often share a belt: each line and cross once
    local seen = {}
    for _, mb in ipairs(sel_area.members) do
      local r = storage.lg_trace and storage.lg_trace[mb.un]
      if r then
        for _, l in ipairs(r.lines or {}) do
          local k = string.format("%.1f,%.1f,%.1f,%.1f", l[1], l[2], l[3], l[4])
          if not seen[k] then seen[k] = true; tl[#tl + 1] = l end
        end
        if r.stop then
          local k = string.format("x%.1f,%.1f", r.stop[1], r.stop[2])
          if not seen[k] then seen[k] = true; stops[#stops + 1] = r.stop end
        end
        for _, v in ipairs(r.via or {}) do
          local k = string.format("v%.1f,%.1f", v[1], v[2])
          if not seen[k] then seen[k] = true; vias[#vias + 1] = v end
        end
      end
    end
  elseif s and s.t == "chest" then
    local r = storage.lg_trace and storage.lg_trace[s.un]
    if r then
      tl, stops, vias = r.lines or {}, r.stop and { r.stop } or {}, r.via or {}
      tcol = (r.main and data.colors and data.colors[r.main]) or LG.OTHER
    end
  end
  if #tl > 0 or #stops > 0 then
    group("bt:sel", { tl, stops, tcol, vias }, function()
      for _, l in ipairs(tl) do
        add(rendering.draw_line, { color = T.BG, width = LG.BW.W + 10, from = { l[1], l[2] }, to = { l[3], l[4] } })
      end
      for _, l in ipairs(tl) do
        add(rendering.draw_line, { color = tcol, width = LG.BW.W, from = { l[1], l[2] }, to = { l[3], l[4] } })
      end
      for _, p in ipairs(LG.line_ends(tl)) do port(p[1], p[2], LG.BW.PORT, tcol) end
      -- chests the trace went through: where the line turns from belts to the chest's feeders
      for _, p in ipairs(vias) do port(p[1], p[2], LG.BW.PORT, tcol) end
      for _, p in ipairs(stops) do
        local d = 0.45
        add(rendering.draw_line, { color = { 0.95, 0.25, 0.2 }, width = 8, from = { p[1] - d, p[2] - d }, to = { p[1] + d, p[2] + d } })
        add(rendering.draw_line, { color = { 0.95, 0.25, 0.2 }, width = 8, from = { p[1] - d, p[2] + d }, to = { p[1] + d, p[2] - d } })
      end
    end)
  end
  local ml = LG.bw_lines(surface)
  if #ml > 0 then
    group("bt:marks", { ml }, function()
      for _, l in ipairs(ml) do
        add(rendering.draw_line, { color = LG.BW.COLOR, width = LG.BW.W, from = { l[1], l[2] }, to = { l[3], l[4] } })
      end
      for _, p in ipairs(LG.line_ends(ml)) do port(p[1], p[2], LG.BW.PORT, LG.BW.COLOR) end
    end)
  end
  -- the picked chest: a bright outline in its own status colour
  if pick and sel_a then
    for _, mb in ipairs(sel_a.members) do
      if mb.un == pick then
        local c = sel_a.kind == "req" and LG.CL_STATE[mb.state or 0] or GR.YELLOW
        local hw, hh = (mb.hw or 0.5) + 0.2, (mb.hh or 0.5) + 0.2
        group("c:pick", { mb.x, mb.y, hw, hh, mb.state or 0 }, function()
          add(rendering.draw_rectangle, { color = T.BG, width = 16, filled = false,
            left_top = { mb.x - hw, mb.y - hh }, right_bottom = { mb.x + hw, mb.y + hh } })
          add(rendering.draw_rectangle, { color = c, width = 8, filled = false,
            left_top = { mb.x - hw, mb.y - hh }, right_bottom = { mb.x + hw, mb.y + hh } })
        end)
        break
      end
    end
  end
  -- requester meters last: they change the most, so a refresh rarely has to restack.
  -- One segment per chest, each filled to that chest's requests in its own colour.
  for _, a in ipairs(data.areas) do
    if a.kind == "req" then
      local mt = LG.tr_meter(a)
      local mine = pick and sel_a == a and pick or nil
      local inputs = { mt.x1, mt.x2, mt.y1, mt.y2, mine or 0 }
      for _, sg in ipairs(mt.segs) do inputs[#inputs + 1] = { sg.x1, sg.x2, sg.fill, sg.state } end
      group("b:" .. a.key, inputs, function()
        add(rendering.draw_rectangle, { color = T.BG, filled = true, left_top = { mt.x1, mt.y1 }, right_bottom = { mt.x2, mt.y2 } })
        for _, sg in ipairs(mt.segs) do
          local lit = not mine or sg.un == mine
          local c = LG.CL_STATE[sg.state]
          -- the empty part of a segment, so the segments read apart
          add(rendering.draw_rectangle, { color = LG.tr_rgba(c, lit and 0.22 or 0.1), filled = true,
            left_top = { sg.x1, mt.y1 }, right_bottom = { sg.x2, mt.y2 } })
          if sg.fill > 0 then
            add(rendering.draw_rectangle, { color = LG.tr_rgba(c, lit and 0.85 or 0.3), filled = true,
              left_top = { sg.x1, mt.y1 }, right_bottom = { sg.x1 + (sg.x2 - sg.x1) * sg.fill, mt.y2 } })
          end
          if mine and sg.un == mine then
            add(rendering.draw_rectangle, { color = GR.YELLOW, width = 4, filled = false,
              left_top = { sg.x1, mt.y1 }, right_bottom = { sg.x2, mt.y2 } })
          end
        end
      end)
    end
  end
  -- groups no longer drawn
  for _, g in pairs(old) do EV.kill(g.objs) end
  -- restack: everything from the first redrawn group on goes to the front, in order
  local flat, moved, stuck = {}, false, false
  for _, g in ipairs(order) do
    if not g.kept then moved = true end
    for _, o in ipairs(g.objs) do
      if o.valid then
        flat[#flat + 1] = o
        if moved and g.kept and not stuck then
          stuck = not pcall(function() o.bring_to_front() end)
        end
      end
    end
    for _, seg in ipairs(g.segs) do anim.segs[#anim.segs + 1] = seg end
    g.kept = nil
  end
  st.tr_draw, st.tr_groups, st.tr_groups_rm = flat, new, rm
  if stuck then
    -- this game version can't restack drawings: draw everything again instead
    st.tr_groups = nil
    return LG.tr_draw(player, st)
  end
  m.labels = labels
  st.tr_rm_now = rm
  LG.tr_labels(player, st)
  LG.tr_anim(st, game.tick)
end

-- A requester area's meter under its box: where it sits and one segment per chest (left to
-- right as the chests stand; a wider gap where the row of chests has a gap). Too many chests
-- for the width: one segment for the whole area.
function LG.tr_meter(a)
  local bw = a.x2 - a.x1
  local bh = math.max(1.2, math.min(5, bw * 0.06))
  local mt = { x1 = a.x1, x2 = a.x2, y1 = a.y2 + 0.4, y2 = a.y2 + 0.4 + bh, segs = {} }
  local ms = a.members
  local n = #ms
  local g = math.min(0.25, bw * 0.02)
  local gaps = {}
  local total = 0
  for i = 2, n do
    local p, q = ms[i - 1], ms[i]
    local apart = math.abs(q.x - p.x) - (p.hw or 0.5) - (q.hw or 0.5) > 0.3
    gaps[i] = apart and g * 3 or g
    total = total + gaps[i]
  end
  local w = n > 0 and (bw - total) / n or 0
  local fill = math.floor(math.min(1, a.fill or 0) * 100 + 0.5) / 100
  if n <= 1 or w < 0.3 then
    mt.segs[1] = { x1 = a.x1, x2 = a.x2, fill = fill, state = a.state or 0, un = n == 1 and ms[1].un or nil }
    return mt
  end
  local x = a.x1
  for i, mb in ipairs(ms) do
    if i > 1 then x = x + gaps[i] end
    local f = math.floor(math.min(1, mb.fill or 0) * 100 + 0.5) / 100
    mt.segs[i] = { x1 = x, x2 = x + w, fill = f, state = mb.state or 0, un = mb.un }
    x = x + w
  end
  return mt
end

-- Boxed labels for the selected routes, sized in tiles from the route's length.
function LG.tr_labels(player, st)
  EV.kill(st.tr_label)
  st.tr_label = {}
  local m = st.tr_map
  local surface = m and game.surfaces[m.surface]
  if not (m and surface and m.labels) then return end
  for _, r in ipairs(m.labels) do
    local proto = prototypes.item[r.item]
    local rate = LG.fmt(r.rate)
    local dx0, dy0 = r.p2[1] - r.p1[1], r.p2[2] - r.p1[2]
    -- the view is framed on the route, so size the label from the route's length
    local h = math.max(1.2, math.min(5, math.sqrt(dx0 * dx0 + dy0 * dy0) * 0.035))
    local chars = #(r.item) + #rate + 8
    local w = chars * h * 0.34 + h * 1.0
    local mx, my = (r.p1[1] + r.p2[1]) / 2, (r.p1[2] + r.p2[2]) / 2
    -- beside the line, not on it
    local dx, dy = r.p2[1] - r.p1[1], r.p2[2] - r.p1[2]
    local len = math.max(math.sqrt(dx * dx + dy * dy), 0.01)
    local nx, ny = -dy / len, dx / len
    if ny > 0 then nx, ny = -nx, -ny end
    local off = r.w / 64 + h * 1.1
    local cx, cy = mx + nx * off, my + ny * off
    local rm = LG.tr_rm(player, st)
    local function add(fn, args)
      args.surface, args.players, args.render_mode = surface, { player }, rm
      local ok, o = pcall(fn, args)
      if ok then st.tr_label[#st.tr_label + 1] = o end
    end
    add(rendering.draw_rectangle, { color = LG.TR.BG, filled = true,
      left_top = { cx - w / 2, cy - h * 0.75 }, right_bottom = { cx + w / 2, cy + h * 0.75 } })
    add(rendering.draw_rectangle, { color = GR.YELLOW, width = 2, filled = false,
      left_top = { cx - w / 2, cy - h * 0.75 }, right_bottom = { cx + w / 2, cy + h * 0.75 } })
    add(rendering.draw_text, { text = { "production-plus.tr-label", "[item=" .. r.item .. "]", proto and proto.localised_name or r.item, rate },
      color = GR.YELLOW, target = { cx, cy }, scale = h / 0.55, scale_with_zoom = false, use_rich_text = true,
      alignment = "center", vertical_alignment = "middle" })
  end
end

-- Move every dot along its track (dots enter at the start and leave at the end).
function LG.tr_anim(st, tick, view)
  local anim = st.tr_anim
  if not anim then return end
  local t = tick / 60
  for _, seg in ipairs(anim.segs) do
    if not seg.x2 then
      seg.x2, seg.y2 = seg.x + seg.ux * seg.len, seg.y + seg.uy * seg.len
    end
    -- off screen: skip; it catches up on the first move after it comes into view
    if not view or not (math.max(seg.x, seg.x2) < view[1] or math.min(seg.x, seg.x2) > view[3]
      or math.max(seg.y, seg.y2) < view[2] or math.min(seg.y, seg.y2) > view[4]) then
    local base = (t * seg.speed) % seg.sp
    for k, o in ipairs(seg.objs) do
      if o.valid then
        local d = base + (k - 1) * seg.sp
        o.target = { seg.x + seg.ux * d, seg.y + seg.uy * d }
      end
    end
    end
  end
end

-- The map area the player sees, in tiles ({ x1, y1, x2, y2 }), padded; nil if unknown.
function LG.tr_view(player)
  local v
  pcall(function()
    local p, z, res = player.position, player.zoom, player.display_resolution
    if not (p and z and z > 0 and res) then return end
    local hw = res.width / (32 * z) / 2 + LG.TR.ANIM_PAD
    local hh = res.height / (32 * z) / 2 + LG.TR.ANIM_PAD
    v = { p.x - hw, p.y - hh, p.x + hw, p.y + hh }
  end)
  return v
end

function LG.tr_row_caption(r, i)
  local proto = prototypes.item[r.item]
  return { "production-plus.tr-row", i, "[item=" .. r.item .. "]", proto and proto.localised_name or r.item, r.from.name, r.to.name, LG.fmt(r.rate) }
end

function LG.tr_panel(player, st)
  EV.panel_close(player, st)
  local m = st.tr_map
  if not m then return end
  local f = player.gui.screen.add { type = "frame", name = EV.P.NAME, direction = "vertical" }
  f.style.width = EV.P.W + 144
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.style.vertical_align = "center"
  bar.add { type = "label", style = "frame_title", caption = { "production-plus.tr-panel" }, ignored_by_interaction = true }
  local push = bar.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "tr_close" } }
  local sub = f.add { type = "label", caption = { "production-plus.tr-sub", m.data.minutes } }
  sub.style.font_color = CLR.LABEL
  local inner = f.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  local sp = inner.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = EV.P.ROWS * EV.P.ROW_H
  sp.style.width = EV.P.W + 120
  local rows = {}
  st.tr_sp = sp
  st.tr_none = sp.add { type = "label", caption = { "production-plus.lg-flow-none" } }
  st.tr_none.style.single_line = false
  st.tr_none.style.maximal_width = EV.P.W + 104
  st.tr_none.visible = #m.data.routes == 0
  for i, r in ipairs(m.data.routes) do
    if i > LG.TR.ROWS then break end
    rows[i] = LG.tr_add_row(sp, m, r, i)
  end
  st.tr_panel = rows
  st.tr_det = f.add { type = "flow", direction = "vertical" }
  LG.tr_details(player, st)
  EV.panel_place(player, f)
end

function LG.tr_add_row(sp, m, r, i)
  local on = m.sel and m.sel.t == "route" and m.sel.key == r.key
  local tags = { pp = "tr_pick", i = i }
  local fr = sp.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tags }
  fr.style.width = EV.P.W + 108
  local lab = fr.add { type = "label", caption = LG.tr_row_caption(r, i), tags = tags }
  lab.style.maximal_width = EV.P.W + 100
  lab.style.left_padding = 6
  if on then lab.style.font_color = CLR.SELECTED_TEXT end
  return { frame = fr, label = lab, key = r.key }
end

-- The cluster a selection points at (a box, or the box around a chest).
function LG.tr_sel_area(m)
  local s = m and m.sel
  if not (s and m.data) then return end
  for _, a in ipairs(m.data.areas) do
    if s.t == "area" and a.key == s.key then return a end
    if s.t == "chest" then
      for _, p in ipairs(a.members) do if p.un == s.un then return a end end
    end
  end
end

-- Cluster details under the routes: every requested item on its own row, what feeds it;
-- for providers what the machines make and where it goes.
function LG.tr_details(player, st)
  local det = st.tr_det
  if not (det and det.valid) then
    -- a panel from an older build (kept in the save) has no details section: rebuild it
    local pf = player.gui.screen[EV.P.NAME]
    if st.tr_map and pf and pf.valid and not st.tr_rebuilding then
      st.tr_rebuilding = true
      LG.tr_panel(player, st)
      st.tr_rebuilding = nil
    end
    return
  end
  -- drawn into a recorder first: when the layout is unchanged only the numbers and colours
  -- are updated in place, so the details keep their scroll position between refreshes
  local rec = LG.rec_el({})
  LG.tr_details_fill(player, st, rec)
  local m = st.tr_map
  local sel = m and m.sel
  local key = sel and ((sel.t or "") .. "|" .. tostring(sel.key or sel.un or "")) or ""
  -- a new selection starts at the top; the same one keeps its scroll position
  if st.tr_det_key ~= key or not st.tr_det_sigs then
    det.clear()
    st.tr_det_sigs = {}
    st.tr_det_key = key
  end
  LG.merge(det, rec, st.tr_det_sigs)
end

-- What one chest holds or asks for: icons and the main item's name.
function LG.cl_contents(kind, mb)
  if kind == "req" then
    local list, main, mv = {}, nil, -1
    for nm, v in pairs(mb.want or {}) do
      list[#list + 1] = nm
      if v > mv then main, mv = nm, v end
    end
    if not main then return { "", "?" } end
    table.sort(list, function(x, y) return mb.want[x] > mb.want[y] end)
    local icons = ""
    for i = 1, math.min(3, #list) do icons = icons .. "[item=" .. list[i] .. "]" end
    local proto = prototypes.item[main]
    return { "", icons, " ", proto and proto.localised_name or main, #list > 1 and { "production-plus.lg-cl-more", #list - 1 } or "" }
  end
  local main = mb.main
  if not main then return { "", "?" } end
  local proto = prototypes.item[main]
  return { "", "[item=" .. main .. "] ", proto and proto.localised_name or main }
end

-- The details of one chest of an area, shaped like an area: its own requests, and only the
-- trips to or from it on the area's routes.
function LG.tr_chest_view(m, a, mb, idx)
  local hw, hh = mb.hw or 0.5, mb.hh or 0.5
  local v = { kind = a.kind, key = a.key, members = { mb }, min = a.min, chest = mb.un,
    x1 = mb.x - hw, x2 = mb.x + hw, y1 = mb.y - hh, y2 = mb.y + hh, inn = {}, out = {}, routes = {} }
  local mins = math.max(a.min or 1, 1 / 6)
  for _, r in ipairs(m.data.routes) do
    if r.to.key == a.key or r.from.key == a.key then
      local n = 0
      for _, e in ipairs(r.trips or {}) do
        if e.dst == mb.un then v.inn[r.item] = (v.inn[r.item] or 0) + e.n; n = n + e.n end
        if e.src == mb.un then v.out[r.item] = (v.out[r.item] or 0) + e.n; n = n + e.n end
      end
      if n > 0 then
        v.routes[#v.routes + 1] = { item = r.item, from = r.from, to = r.to, key = r.key,
          rate = (r.n and r.n > 0) and r.rate * n / r.n or n / mins }
      end
    end
  end
  local tin = 0
  for _, x in pairs(v.inn) do tin = tin + x end
  v.rate_in = tin / mins
  if a.kind == "req" then
    v.want, v.have, v.inc = mb.want or {}, {}, mb.inc or {}
    for nm, w in pairs(v.want) do v.have[nm] = math.min((mb.have or {})[nm] or 0, w) end
    v.fill, v.state = mb.fill or 0, mb.state or 0
  else
    v.main, v.machines, v.cap = mb.main, mb.machines, mb.cap
  end
  v.long = { "production-plus.tr-det-chest-head", idx, #a.members, LG.cl_contents(a.kind, mb) }
  v.name = v.long
  return v
end

-- The chest picker's line for chest i: number, contents and (requesters) how full.
function LG.tr_chest_item(a, i)
  local mb = a.members[i]
  if a.kind == "req" then
    return { "production-plus.tr-det-chest-req", i, LG.cl_contents("req", mb), math.floor((mb.fill or 0) * 100 + 0.5) }
  end
  return { "production-plus.tr-det-chest-prov", i, LG.cl_contents(a.kind, mb) }
end

function LG.tr_details_fill(player, st, det)
  local m = st.tr_map
  local area = LG.tr_sel_area(m)
  if not area then return end
  -- one chest picked: everything below is about that chest
  local s = m.sel
  local idx
  if s and s.t == "chest" then
    for i, p in ipairs(area.members) do if p.un == s.un then idx = i break end end
  end
  local a = idx and LG.tr_chest_view(m, area, area.members[idx], idx) or area
  local W = EV.P.W + 120
  local CW = W - 30    -- inside the scroll pane: its padding and scroll bar
  local head = det.add { type = "flow", direction = "horizontal" }
  head.style.vertical_align = "center"
  head.style.top_margin = 8
  -- click the name: centre the map on the chest (or the whole area)
  local cx, cy = (a.x1 + a.x2) / 2, (a.y1 + a.y2) / 2
  local hl = head.add { type = "label", style = "caption_label", caption = a.long or a.name,
    tags = { pp = "tr_center", x = cx, y = cy, s = m.surface }, tooltip = { "production-plus.tr-det-center-tooltip" } }
  hl.style.maximal_width = W - 30
  local push = head.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  head.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "tr_unsel" },
    tooltip = { "production-plus.tr-det-close-tooltip" } }
  -- chest picker: all chests, or one (highlighted on the map, the view doesn't move)
  if #area.members > 1 then
    local row = det.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 4
    row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/left_arrow", "utility/questionmark"),
      tags = { pp = "tr_chest_step", d = -1 }, tooltip = { "production-plus.tr-det-prev" } }
    local items = { { "production-plus.tr-det-all", #area.members } }
    for i = 1, #area.members do items[#items + 1] = LG.tr_chest_item(area, i) end
    local dd = row.add { type = "drop-down", items = items, selected_index = (idx or 0) + 1, tags = { pp = "tr_chest_dd" },
      tooltip = { "production-plus.tr-det-pick-tooltip" } }
    dd.style.horizontally_stretchable = true
    dd.style.maximal_width = W - 64
    row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/right_arrow", "utility/questionmark"),
      tags = { pp = "tr_chest_step", d = 1 }, tooltip = { "production-plus.tr-det-next" } }
  end
  local inner = det.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  local sp = inner.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
  sp.style.maximal_height = 10 * EV.P.ROW_H
  sp.style.width = W
  sp.style.padding = 6
  local function lab(parent, cap, color, width)
    local l = parent.add { type = "label", caption = cap }
    if color then l.style.font_color = color end
    if width then l.style.width = width end
    return l
  end
  local function iname(nm)
    local proto = prototypes.item[nm]
    return { "", "[item=" .. nm .. "] ", proto and proto.localised_name or nm }
  end
  local mins = math.max(a.min or 1, 1 / 6)
  local d = LG.data()
  local nk = a.key:match("^(.-)#")
  local nd = nk and d.nets[nk]
  local net = nd and nd.net
  if not (net and net.valid) then net = nil end
  local ax, ay = (a.x1 + a.x2) / 2, (a.y1 + a.y2) / 2
  local function far(x, y) return LG.where(x - ax, y - ay) end
  local function sub(cap, color, top)
    local l = lab(sp, cap, color or CLR.LABEL)
    l.style.left_margin = 20
    l.style.maximal_width = CW - 20
    l.style.single_line = false
    if top then l.style.top_margin = top end
    return l
  end
  local function section(key)
    local l = lab(sp, { "production-plus." .. key }, CLR.LABEL)
    l.style.top_margin = 8
  end
  local function note(cap, color)
    local fr = sp.add { type = "frame", style = "deep_frame_in_shallow_frame" }
    fr.style.top_margin = 6
    fr.style.padding = 4
    fr.style.maximal_width = CW
    local l = fr.add { type = "label", caption = cap }
    l.style.single_line = false
    l.style.maximal_width = CW - 12
    l.style.font_color = color
    return l
  end
  local function go_button(parent, x, y)
    local b = parent.add { type = "sprite-button", style = "mini_button", sprite = "utility/map",
      tags = { pp = "lg_go", x = x, y = y, s = m.surface }, tooltip = { "production-plus.lg-go-tooltip" } }
    return b
  end
  -- one source or destination of a route: machines (with type) or the cluster's name
  local function place_row(r, other)
    local fl = sp.add { type = "flow", direction = "horizontal" }
    fl.style.vertical_align = "center"
    fl.style.left_margin = 20
    fl.style.width = CW - 20
    local cap
    local ms = other.kind == "prov" and LG.area_machines(other) or nil
    local top = ms and ms[1]
    if top then
      local proto = prototypes.entity[top.name]
      cap = { "production-plus.tr-det-src-m", "[entity=" .. top.name .. "]", proto and proto.localised_name or top.name, top.n }
    else
      cap = other.name
    end
    local ox, oy = (other.x1 + other.x2) / 2, (other.y1 + other.y2) / 2
    local l = fl.add { type = "label", caption = { "production-plus.tr-det-src", cap, LG.fmt(r.rate), far(ox, oy) } }
    l.style.maximal_width = CW - 48
    l.style.single_line = false
    local push = fl.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    go_button(fl, ox, oy)
  end
  local function by_item(routes)
    local g, order = {}, {}
    for _, r in ipairs(routes) do
      if not g[r.item] then g[r.item] = { item = r.item, rate = 0, list = {} }; order[#order + 1] = g[r.item] end
      g[r.item].rate = g[r.item].rate + r.rate
      table.insert(g[r.item].list, r)
    end
    table.sort(order, function(x, y) return x.rate > y.rate end)
    return order
  end
  local function route_groups(routes, side)
    for _, g in ipairs(by_item(routes)) do
      local h = lab(sp, { "production-plus.tr-det-item-rate", iname(g.item), LG.fmt(g.rate), #g.list }, { 1, 0.9, 0.75 })
      h.style.top_margin = 4
      h.style.maximal_width = CW
      h.style.single_line = false
      table.sort(g.list, function(x, y) return x.rate > y.rate end)
      for _, r in ipairs(g.list) do place_row(r, r[side]) end
    end
  end
  -- routes in and out of this cluster
  local fed, goes = {}, {}
  for _, r in ipairs(a.routes or m.data.routes) do
    if r.to == a or (r.to.key == a.key) then fed[#fed + 1] = r end
    if r.from == a or (r.from.key == a.key) then goes[#goes + 1] = r end
  end
  if a.kind == "req" then
    local stock = net and LG.stock(nd, net) or {}
    local items, inc_total = {}, 0
    for nm, w in pairs(a.want) do
      local h, inc = a.have[nm] or 0, (a.inc or {})[nm] or 0
      inc_total = inc_total + inc
      local need = math.max(0, w - h - inc)
      local stored = 0
      if net then pcall(function() stored = math.max(0, net.get_item_count(nm)) end) end
      local fill = w > 0 and h / w or 1
      local state = (fill >= 0.9 or need == 0) and 0 or (stored >= need and 1 or 2)
      items[#items + 1] = { nm = nm, w = w, h = h, inc = inc, need = need, stored = stored, fill = fill, state = state,
        rate = (a.inn[nm] or 0) / mins }
    end
    table.sort(items, function(x, y)
      if x.state ~= y.state then return (x.state == 0 and 9 or -x.state) < (y.state == 0 and 9 or -y.state) end
      return x.w > y.w
    end)
    -- the problems first, one line each
    local shown = 0
    for _, it in ipairs(items) do
      if it.state > 0 and shown < 3 then
        shown = shown + 1
        if it.state == 2 then
          note({ "production-plus.tr-det-ban-made", iname(it.nm), LG.fmt(it.stored), LG.fmt(it.need) }, LG.CL_STATE[2])
        else
          note({ "production-plus.tr-det-ban-bots", iname(it.nm), LG.stacks(it.nm, it.stored) }, LG.CL_STATE[1])
        end
      end
    end
    local sm = lab(sp, { "production-plus.tr-det-req-sum", LG.fmt(a.rate_in), math.floor(a.fill * 100 + 0.5), LG.fmt(inc_total) })
    sm.style.top_margin = 6
    section("tr-det-items")
    for _, it in ipairs(items) do
      local c = LG.CL_STATE[it.state]
      local fl = sp.add { type = "flow", direction = "horizontal" }
      fl.style.vertical_align = "center"
      fl.style.top_margin = 4
      fl.style.width = CW
      local l = fl.add { type = "label", caption = iname(it.nm), tooltip = iname(it.nm) }
      l.style.maximal_width = CW - 112
      local push = fl.add { type = "empty-widget" }
      push.style.horizontally_stretchable = true
      local bar = fl.add { type = "progressbar", value = math.min(1, it.fill) }
      bar.style.width = 52
      bar.style.color = c
      local pl = fl.add { type = "label", caption = string.format("%d%%", math.floor(it.fill * 100 + 0.5)) }
      pl.style.width = 46
      pl.style.horizontal_align = "right"
      sub({ "production-plus.tr-det-have", LG.fmt(it.h), LG.fmt(it.w), LG.fmt(it.inc) })
      if it.stored <= 0 then
        sub({ "production-plus.tr-det-stored-none" })
      else
        local s = stock[it.nm]
        local wh = ""
        if s then
          local sx, sy, sn = 0, 0, 0
          for _, ch in ipairs(s.list) do sx, sy, sn = sx + ch.x * ch.n, sy + ch.y * ch.n, sn + ch.n end
          if sn > 0 then wh = { "production-plus.tr-det-where", s.st, s.pr, far(sx / sn, sy / sn) } end
        end
        sub({ "production-plus.tr-det-stored", LG.stacks(it.nm, it.stored), wh })
      end
      if it.state == 0 then
        sub({ "production-plus.tr-det-in-ok", LG.fmt(it.rate) }, c)
      elseif it.state == 1 then
        if it.rate > 0 then sub({ "production-plus.tr-det-in-bots", LG.fmt(it.rate), math.max(1, math.ceil(it.need / it.rate)) }, c)
        else sub({ "production-plus.tr-det-in-bots0" }, c) end
      else
        local moving = it.stored > 0 and { "production-plus.tr-det-moving", LG.fmt(it.stored) } or ""
        sub({ "production-plus.tr-det-in-made", LG.fmt(it.rate), LG.fmt(it.need - it.stored), moving }, c)
      end
    end
    if #fed > 0 then
      section("tr-det-fed")
      route_groups(fed, "from")
    end
    -- what to do
    local tips = {}
    local slow = {}
    for _, it in ipairs(items) do if it.state == 1 and #slow < 5 then slow[#slow + 1] = iname(it.nm) end end
    if #slow > 0 then tips[#tips + 1] = { "production-plus.tr-det-tip-bots", LG.join(slow) } end
    for _, it in ipairs(items) do
      if it.state == 2 and #tips < 3 then
        local idle, total, ename, why = 0, 0, nil, nil
        for _, r in ipairs(fed) do
          if r.item == it.nm and r.from.kind == "prov" then
            for _, mt in ipairs(LG.area_machines(r.from)) do
              total = total + mt.n
              idle = idle + (mt.n - mt.run)
              ename = ename or mt.name
              why = why or mt.why
            end
          end
        end
        if idle > 0 then
          local proto = prototypes.entity[ename]
          tips[#tips + 1] = { "production-plus.tr-det-tip-idle", iname(it.nm), idle, total, proto and proto.localised_name or ename,
            why and { "production-plus.tr-why-" .. why } or { "production-plus.tr-why-other" } }
        else
          tips[#tips + 1] = { "production-plus.tr-det-tip-made", iname(it.nm) }
        end
      end
    end
    if #tips > 0 then
      local cap = { "" }
      for i, t in ipairs(tips) do if i > 1 then cap[#cap + 1] = "\n" end; cap[#cap + 1] = t end
      note(cap, LG.CL_STATE[1])
    end
  else
    local ms = LG.area_machines(a)
    local out = 0
    for _, v in pairs(a.out) do out = out + v end
    local n, run, can = 0, 0, 0
    for _, mt in ipairs(ms) do n, run, can = n + mt.n, run + mt.run, can + mt.can end
    if n > 0 then
      lab(sp, { "production-plus.tr-det-prov-sum", LG.fmt(out / mins), run, n, #a.members })
      section("tr-det-machines")
      for _, mt in ipairs(ms) do
        local proto = prototypes.entity[mt.name]
        local fl = sp.add { type = "flow", direction = "horizontal" }
        fl.style.vertical_align = "center"
        fl.style.width = CW
        local ml = fl.add { type = "label", caption = { "production-plus.tr-det-src-m", "[entity=" .. mt.name .. "]", proto and proto.localised_name or mt.name, mt.n } }
        ml.style.maximal_width = CW - 12
        local why = {}
        for k, v in pairs(mt.whys) do if #why < 4 then why[#why + 1] = { "production-plus.tr-det-why-n", v, { "production-plus.tr-why-" .. k } } end end
        if #why > 0 then
          sub({ "production-plus.tr-det-running-idle", mt.run, LG.fmt(mt.can), LG.join(why) }, LG.CL_STATE[1])
        else
          sub({ "production-plus.tr-det-running", mt.run, LG.fmt(mt.can) })
        end
      end
    else
      lab(sp, { "production-plus.tr-det-out", LG.fmt(out / mins) })
      if a.cap then
        section("tr-det-makes")
        local list = {}
        for nm in pairs(a.cap) do list[#list + 1] = nm end
        table.sort(list, function(x, y) return a.cap[x] > a.cap[y] end)
        for _, nm in ipairs(list) do lab(sp, { "production-plus.tr-det-item-can", iname(nm), LG.fmt(a.cap[nm]) }) end
      else
        sub({ "production-plus.tr-det-untraced" })
      end
    end
    for _, c in ipairs(LG.trace_note(a)) do sub(c) end
    if #goes > 0 then
      section("tr-det-goes")
      route_groups(goes, "to")
    end
    if #fed > 0 then
      section("tr-det-fed")
      route_groups(fed, "from")
    end
    if n > 0 then
      if run < n then
        note({ "production-plus.tr-det-tip-prov-idle", LG.fmt(out / mins), LG.fmt(can), n - run }, LG.CL_STATE[1])
      else
        note({ "production-plus.tr-det-tip-prov", LG.fmt(out / mins), LG.fmt(can) }, CLR.LABEL)
      end
    end
  end
end

-- What a provider area's traces filtered by past chests, and whether a limit stopped them.
function LG.trace_note(a)
  local items, set, src, dstop, none = {}, {}, nil, false, false
  for _, mem in ipairs(a.members or {}) do
    if mem.dstop then dstop = true end
    if mem.fsrc == "none" then none = true
    elseif mem.fsrc then
      src = (src == nil or src == mem.fsrc) and mem.fsrc or "both"
      for _, nm in ipairs(mem.flt or {}) do if not set[nm] then set[nm] = true; items[#items + 1] = nm end end
    end
  end
  local out = {}
  if #items > 0 then
    local icons = ""
    for i, nm in ipairs(items) do if i <= 6 then icons = icons .. "[item=" .. nm .. "]" end end
    out[#out + 1] = { "production-plus.tr-det-filter", { "production-plus.tr-det-fsrc-" .. src }, icons }
  end
  if none then out[#out + 1] = { "production-plus.tr-det-fnone" }
  elseif dstop then out[#out + 1] = { "production-plus.tr-det-dstop", LG.CHEST_DEPTH } end
  return out
end

-- "140 tiles N" from an offset in tiles.
LG.COMPASS = { "E", "SE", "S", "SW", "W", "NW", "N", "NE" }
function LG.where(dx, dy)
  local dist = math.sqrt(dx * dx + dy * dy)
  if dist < 8 then return { "production-plus.tr-det-here" } end
  local ang = math.atan2(dy, dx)          -- y grows southwards
  local i = math.floor((ang / (2 * math.pi)) * 8 + 0.5) % 8 + 1
  return { "production-plus.tr-det-dist", LG.fmt(math.floor(dist + 0.5)), LG.COMPASS[i] }
end

-- "300 (3 stacks)" / "40".
function LG.stacks(nm, n)
  local proto = prototypes.item[nm]
  local ss = proto and proto.stack_size or 0
  if ss > 0 and n >= ss then return { "production-plus.tr-det-stacks", LG.fmt(n), math.floor(n / ss + 0.5) } end
  return LG.fmt(n)
end

-- "A, B, C" from localised parts.
function LG.join(list)
  local out = { "" }
  for i, x in ipairs(list) do
    if i > 1 then out[#out + 1] = ", " end
    out[#out + 1] = x
  end
  return out
end

-- Where each item sits in storage and provider chests (bots can take it from either), every 3 s.
function LG.stock(nd, net)
  local c = nd.stock_c
  if c and game.tick - c.t < LG.SUB.CACHE then return c.items end
  local items = {}
  local seen = {}
  local function scan(points, kind)
    for i, pt in ipairs(points or {}) do
      if i > 3000 then break end
      local o = pt.owner
      if o and o.valid and o.unit_number and not seen[o.unit_number] then
        seen[o.unit_number] = true
        local mode = o.type == "logistic-container" and o.prototype.logistic_mode
        if kind == "st" or mode == "passive-provider" or mode == "active-provider" or mode == "storage" then
          local inv = o.get_inventory(defines.inventory.chest)
          if inv then
            local here = {}
            for _, it in ipairs(inv.get_contents()) do here[it.name] = (here[it.name] or 0) + it.count end
            local p = o.position
            for nm, n in pairs(here) do
              local s = items[nm]
              if not s then s = { st = 0, pr = 0, list = {} }; items[nm] = s end
              if kind == "st" or mode == "storage" then s.st = s.st + 1 else s.pr = s.pr + 1 end
              s.list[#s.list + 1] = { x = p.x, y = p.y, n = n }
            end
          end
        end
      end
    end
  end
  pcall(function() scan(net.storage_points, "st") end)
  pcall(function() scan(net.provider_points, "pr") end)
  nd.stock_c = { t = game.tick, items = items }
  return items
end

-- Machines feeding a provider cluster, by type, with their live state.
function LG.idle_why(status)
  local S = defines.entity_status
  if not LG.WHY then
    LG.WHY = {}
    for k, v in pairs({ no_ingredients = "ing", item_ingredient_shortage = "ing", fluid_ingredient_shortage = "ing",
      no_input_fluid = "ing", full_output = "out", full_burnt_result_output = "out", no_power = "pow", low_power = "pow",
      no_fuel = "fuel", no_recipe = "recipe", disabled_by_control_behavior = "off", disabled_by_script = "off",
      marked_for_deconstruction = "off", frozen = "frozen" }) do
      local ok, code = pcall(function() return S[k] end)
      if ok and code ~= nil then LG.WHY[code] = v end
    end
  end
  return LG.WHY[status] or "other"
end

function LG.area_machines(a)
  local by, seen, order = {}, {}, {}
  local get = game.get_entity_by_unit_number
  for _, mem in ipairs(a.members or {}) do
    for _, mm in ipairs(mem.ms or {}) do
      if mm.u and mm.n and not seen[mm.u] then
        seen[mm.u] = true
        local t = by[mm.n]
        if not t then t = { name = mm.n, n = 0, run = 0, can = 0, whys = {} }; by[mm.n] = t; order[#order + 1] = t end
        t.n = t.n + 1
        for _, r in pairs(mm.out or {}) do t.can = t.can + r end
        local running, why = mm.run, nil
        if get then
          pcall(function()
            local e = get(mm.u)
            if e and e.valid then
              local s = e.status
              running = s == defines.entity_status.working
              if not running then why = LG.idle_why(s) end
            end
          end)
        end
        if running then t.run = t.run + 1
        else
          why = why or "other"
          t.whys[why] = (t.whys[why] or 0) + 1
          if not t.why or t.whys[why] > (t.whys[t.why] or 0) then t.why = why end
        end
      end
    end
  end
  table.sort(order, function(x, y) return x.n > y.n end)
  return order
end

-- Every 5 s: rows are updated in place, added or removed at the end (keeps the scroll position).
function LG.tr_panel_update(player, st)
  local m = st.tr_map
  local rows = st.tr_panel
  local pf = player.gui.screen[EV.P.NAME]
  local n = math.min(#m.data.routes, LG.TR.ROWS)
  local sp = st.tr_sp
  if not (pf and pf.valid and rows and sp and sp.valid and st.tr_none and st.tr_none.valid and st.tr_det and st.tr_det.valid) then
    return LG.tr_panel(player, st)
  end
  st.tr_none.visible = n == 0
  for i = 1, n do
    local r, row = m.data.routes[i], rows[i]
    if row and not (row.frame.valid and row.label.valid) then return LG.tr_panel(player, st) end
    if row then
      row.label.caption = LG.tr_row_caption(r, i)
      row.key = r.key
    else
      rows[i] = LG.tr_add_row(sp, m, r, i)
    end
  end
  for i = #rows, n + 1, -1 do
    if rows[i].frame.valid then rows[i].frame.destroy() end
    rows[i] = nil
  end
  LG.tr_mark_rows(st, true)
  LG.tr_details(player, st)
end

function LG.tr_mark_rows(st, keep_scroll)
  local m = st.tr_map
  for _, row in ipairs(st.tr_panel or {}) do
    if row.frame.valid then
      local on = m and m.sel and m.sel.t == "route" and m.sel.key == row.key
      row.frame.style = on and "pp_cell_selected" or "pp_row"
      row.frame.style.width = EV.P.W + 108
      row.label.style.font_color = on and CLR.SELECTED_TEXT or CLR.WHITE
      if on and not keep_scroll then pcall(function() row.frame.parent.scroll_to_element(row.frame) end) end
    end
  end
end

-- Open the overlay on a planet; optional route key to select and centre on.
function LG.tr_open(player, st, surface, route_key)
  if st.vul_map or st.vul_panel then EV.vul_end(player, st) end
  if st.gr_map then GR.finish(player, st) end
  LG.tr_clear(st)
  st.tr_map = { surface = surface.name, started = game.tick }
  st.tr_map.data = LG.tr_build(player, st, surface)
  storage.tr_players = storage.tr_players or {}
  storage.tr_players[player.index] = true
  storage.lg_watch = storage.lg_watch or {}
  storage.lg_watch[-player.index] = true     -- sample bots faster while the overlay is on
  if route_key then
    st.tr_map.sel = { t = "route", key = route_key }
    local found = false
    for _, r in ipairs(st.tr_map.data.routes) do
      if r.key == route_key then
        found = true
        LG.tr_focus(player, surface, r)
        break
      end
    end
    if not found then
      -- the route dropped out of the window since the list was drawn: show its network instead
      st.tr_map.sel = nil
      local nk = route_key:match("^(.-)#")
      for _, net in ipairs(LG.networks(player.force, surface)) do
        if LG.key(surface.name, net) == nk then
          local _, _, box = LG.center(net)
          PT.focus(player, surface, box[1] - 30, box[2] - 30, box[3] + 30, box[4] + 30, 0)
          found = true
          break
        end
      end
    end
    if not found then
      pcall(function() player.set_controller { type = defines.controllers.remote, position = player.position, surface = surface } end)
    end
  end
  LG.tr_lock_apply(player, st)
  st.tr_rm_now = nil
  LG.tr_draw(player, st)
  st.tr_rm_now = LG.tr_rm(player, st)
  LG.tr_panel(player, st)
  GR.ov_refresh(player)
end

-- Frame a route with every chest it touches, zoomed out far enough for the map drawing.
function LG.tr_focus(player, surface, r)
  local x1, y1 = math.min(r.p1[1], r.p2[1]), math.min(r.p1[2], r.p2[2])
  local x2, y2 = math.max(r.p1[1], r.p2[1]), math.max(r.p1[2], r.p2[2])
  for _, e in ipairs(r.trips) do
    for _, p in ipairs({ e.sp, e.dp }) do
      if p then x1, y1, x2, y2 = math.min(x1, p.x), math.min(y1, p.y), math.max(x2, p.x), math.max(y2, p.y) end
    end
  end
  PT.focus(player, surface, x1, y1, x2, y2, 60)
  GB.ZL.zoom(player, math.min(player.zoom, LG.TR.ZOOM))
end

function LG.tr_pick(player, st, i, stay)
  local m = st.tr_map
  local r = m and m.data.routes[i]
  if not r then return end
  m.sel = { t = "route", key = r.key }
  if not stay then LG.tr_focus(player, game.surfaces[m.surface], r) end
  LG.tr_draw(player, st)
  LG.tr_mark_rows(st)
  LG.tr_details(player, st)
end

-- Chest picker: i = 0 shows the whole area, else chest i is picked (highlighted; the view
-- doesn't move).
function LG.tr_pick_chest(player, st, i)
  local m = st.tr_map
  local a = m and LG.tr_sel_area(m)
  if not a then return end
  local mb = a.members[i]
  if mb then
    m.sel = { t = "chest", un = mb.un, area = a.key }
  else
    m.sel = { t = "area", key = a.key, x = (a.x1 + a.x2) / 2, y = (a.y1 + a.y2) / 2 }
  end
  LG.tr_draw(player, st)
  LG.tr_mark_rows(st)
  LG.tr_details(player, st)
end

-- Arrows: step through All chests, chest 1, 2, ... and round again.
function LG.tr_step_chest(player, st, d)
  local m = st.tr_map
  local a = m and LG.tr_sel_area(m)
  if not a then return end
  local idx = 0
  if m.sel.t == "chest" then
    for i, p in ipairs(a.members) do if p.un == m.sel.un then idx = i break end end
  end
  local n = #a.members + 1
  LG.tr_pick_chest(player, st, ((idx + d) % n + n) % n)
end

-- Map click: a chest, else a trunk, else an area box; empty ground clears the selection.
-- After a rebuild: a selected box whose key changed (its chests regrouped) stays selected
-- as whichever box now covers the same spot.
function LG.tr_keep_sel(m)
  local s = m.sel
  if not (s and s.t == "area" and s.x) then return end
  for _, a in ipairs(m.data.areas) do if a.key == s.key then return end end
  local best
  for _, a in ipairs(m.data.areas) do
    if s.x >= a.x1 and s.x <= a.x2 and s.y >= a.y1 and s.y <= a.y2 then
      if not best or (a.x2 - a.x1) * (a.y2 - a.y1) < (best.x2 - best.x1) * (best.y2 - best.y1) then best = a end
    end
  end
  if best then s.key = best.key end
end

-- What a click at (x, y) on the traffic overlay hits (a selection), or nil.
-- A meter segment picks its chest. Otherwise boxes, as in the power overlay: the smallest
-- box under the click first, each further click there steps to the next one; a chest of
-- the selected box picks that chest.
function LG.tr_hit(m, x, y)
  local sel
  local cur = LG.tr_sel_area(m)
  for _, a in ipairs(m.data.areas) do
    if a.kind == "req" and #a.members > 0 then
      local mt = LG.tr_meter(a)
      if y >= mt.y1 and y <= mt.y2 and x >= mt.x1 and x <= mt.x2 then
        local best, bd
        for _, sg in ipairs(mt.segs) do
          local d = x < sg.x1 and sg.x1 - x or (x > sg.x2 and x - sg.x2 or 0)
          if not bd or d < bd then best, bd = sg, d end
        end
        if best and best.un then return { t = "chest", un = best.un, area = a.key } end
        return { t = "area", key = a.key }
      end
    end
  end
  local hits = {}
  for i, a in ipairs(m.data.areas) do
    if x >= a.x1 and x <= a.x2 and y >= a.y1 and y <= a.y2 then
      hits[#hits + 1] = { a = a, i = i, size = (a.x2 - a.x1) * (a.y2 - a.y1) }
    end
  end
  if #hits > 0 then
    table.sort(hits, function(p, q) if p.size ~= q.size then return p.size < q.size end return p.i < q.i end)
    local k0
    for k, h in ipairs(hits) do if h.a == cur then k0 = k end end
    if k0 then
      for _, p in ipairs(cur.members) do
        if math.abs(p.x - x) <= (p.hw or 0.5) and math.abs(p.y - y) <= (p.hh or 0.5) then
          return { t = "chest", un = p.un, area = cur.key }
        end
      end
      sel = { t = "area", key = hits[k0 % #hits + 1].a.key }
    else
      sel = { t = "area", key = hits[1].a.key }
    end
  end
  if not sel then
    local best, bd
    for i, r in ipairs(m.data.routes) do
      if i <= LG.TR.TOP or LG.tr_involved(m, r) then
        local ax, ay, bx, by = r.p1[1], r.p1[2], r.p2[1], r.p2[2]
        local dx, dy = bx - ax, by - ay
        local l2 = dx * dx + dy * dy
        local t = l2 > 0 and math.max(0, math.min(1, ((x - ax) * dx + (y - ay) * dy) / l2)) or 0
        local px, py = ax + dx * t, ay + dy * t
        local dist = math.sqrt((x - px) ^ 2 + (y - py) ^ 2)
        if dist <= r.w / 64 + 2 and (not bd or dist < bd) then best, bd = r, dist end
      end
    end
    if best then sel = { t = "route", key = best.key } end
  end
  return sel
end

function LG.tr_click(player, st, x, y)
  local m = st.tr_map
  if not (m and m.data) then return end
  local sel = LG.tr_hit(m, x, y)
  if sel and sel.t == "area" then
    for _, a in ipairs(m.data.areas) do
      if a.key == sel.key then sel.x, sel.y = (a.x1 + a.x2) / 2, (a.y1 + a.y2) / 2 break end
    end
  end
  m.sel = sel
  LG.tr_draw(player, st)
  LG.tr_mark_rows(st)
  LG.tr_details(player, st)
end

-- Every 10 ticks: end when the player leaves map view or changes planet; refresh every 5 s.
function LG.tr_tick(tick)
  local tp = storage.tr_players
  if not (tp and next(tp)) then return end
  if tick % 10 ~= 0 then
    if tick % LG.TR.ANIM_EVERY == 0 then
      for index in pairs(tp) do
        local player = game.get_player(index)
        local st = player and player.connected and get_state(index)
        if st and st.tr_anim then LG.tr_anim(st, tick, LG.tr_view(player)) end
      end
    end
    return
  end
  for index in pairs(tp) do
    local player = game.get_player(index)
    local st = player and get_state(index)
    local m = st and st.tr_map
    local away = m and player.connected and LG.tr_away(player, st)
    if away and player.surface.name ~= m.surface then LG.tr_resurface(player, st) end
    local in_map = m and player.connected and player.controller_type == defines.controllers.remote
      and player.surface and player.surface.name == m.surface
    if not (in_map or away) then
      if st then LG.tr_finish(player, st) end
      tp[index] = nil
    elseif tick - (m.data.t or 0) >= LG.TR.EVERY then
      m.data = LG.tr_build(player, st, game.surfaces[m.surface])
      LG.tr_keep_sel(m)
      LG.tr_draw(player, st)
      if not away then LG.tr_panel_update(player, st) end
    else
      if not away and tick % 60 == 0 then
        local pf = player.gui.screen[EV.P.NAME]
        if pf and pf.valid then EV.panel_place(player, pf) end
      end
      LG.tr_anim(st, tick, LG.tr_view(player))
      if st.tr_world or st.tr_keep then LG.tr_follow_view(player, st) end
    end
  end
end

function EV.vul_end(player, st)
  if st then EV.vul_clear(st); st.vul_map = nil end
  if player and player.valid and player.gui.screen[GR.OV.NAME] then GR.ov_refresh(player) end
  if player and not (st and st.gr_map) then EV.panel_close(player, st) end
  if storage.vul_map_players then storage.vul_map_players[player and player.index or 0] = nil end
end

function EV.vul_map_tick(tick)
  local mp = storage.vul_map_players
  if not (mp and next(mp)) or tick % EV.V.SEL_EVERY ~= 0 then return end
  for index in pairs(mp) do
    local player = game.get_player(index)
    local st = player and get_state(index)
    local m = st and st.vul_map
    local in_map = player and player.connected and player.controller_type == defines.controllers.remote
      and player.surface and m and player.surface.name == m.surface
    if not in_map then
      if st then EV.vul_clear(st); st.vul_map = nil end
      if player and not (st and st.gr_map) then EV.panel_close(player, st) end
      mp[index] = nil
    else
      if tick % 60 == 0 then EV.panel_states(player, st) end
    end
    if in_map and m.unit and m.unit.valid then
      EV.sight(player.force, m.unit)
      local view = st.evo_view
      local loc = EV.locate(player.force, m.unit)
      -- vul_marker reads the surface from the view; keep it valid even after the window closed
      st.evo_view = st.evo_view or { surface = m.surface }
      EV.vul_marker(player, st, loc)
      st.evo_view = view
    end
  end
end

if defines.events.on_player_controller_changed then
  script.on_event(defines.events.on_player_controller_changed, function(e)
    local player = game.get_player(e.player_index)
    get_state(e.player_index).ctrl_tick = game.tick   -- (the window stays open across map open/close)
    if player and player.controller_type ~= defines.controllers.remote then
      local st = get_state(e.player_index)
      if st.vul_map or st.vul_panel then EV.vul_end(player, st) end
      if st.gr_map then GR.finish(player, st) end
      if st.tr_map then
        if st.tr_keep then LG.tr_leave(player, st) else LG.tr_finish(player, st) end
      end
    elseif player then
      local st = get_state(e.player_index)
      if st.tr_map and st.tr_out then LG.tr_back(player, st) end
    end
  end)
end

function EV.vul_refresh(player, st, fast)
  local view = st.evo_view
  if not (view and view.vul) then return end
  local force = player.force
  for _, r in ipairs(view.rows) do
    if r.label.valid and (not fast or r == view.sel_row) then
      if r.u and r.u.valid then
        if r == view.sel_row then EV.sight(force, r.u) end
        local loc = EV.locate(force, r.u)
        local cap, col = EV.state_caption(loc)
        r.label.caption = cap
        r.label.style.font_color = col
      end
    end
  end
  -- keep the tab's map drawings live for the selected row (re-made after a map-view session ends)
  local sr = view.sel_row
  if not st.vul_map then
    if not st.vul_tab then EV.tab_show(player, st, sr and sr.ti or nil)
    elseif sr then EV.tab_mark(player, st, sr.ti) end
  end
end

if defines.events.on_segmented_unit_died then
  script.on_event(defines.events.on_segmented_unit_died, function()
    for _, c in pairs(storage.vul or {}) do c.dirty = true end
  end)
end

function EV.build(parent, player, st)
  local surface = resolve_surface(player, st) or player.surface
  local f = parent.add { type = "frame", name = "pp_panel_table", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  -- 0.4.0: planets with nests get one page (Vulcanus keeps its territory layout)
  if not EV.has_territories(surface) then
    local any = (EV.read(surface) or 0) > 0 or (storage.evo and storage.evo[surface.name])
    if not any then
      pcall(function() any = surface.count_entities_filtered { type = "unit-spawner", limit = 1 } > 0 end)
    end
    if any then return GB.en_build(f, player, st, surface) end
  end
  local h = f.add { type = "flow", direction = "horizontal" }
  h.style.padding = { 4, 8, 4, 12 }
  h.style.height = 36
  h.style.vertical_align = "center"
  h.add { type = "label", style = "caption_label", caption = { "production-plus.evolution-title", surface_caption(surface) } }

  if EV.has_territories(surface) then return EV.vul_build(f, player, st, surface) end
  -- spore planets: Evolution (as on Nauvis) and Egg rafts sub-tabs
  if GB.spore_world(surface) then
    st.gb_esub = st.gb_esub or "evolution"
    local push = h.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    for _, k in ipairs({ "evolution", "rafts" }) do
      toggle_button(h, { "production-plus.gb-esub-" .. k }, { pp = "gb_esub", sub = k }, st.gb_esub == k)
    end
    if st.gb_esub == "rafts" then return GB.enemy_build(f, player, st, surface) end
  end

  local v = EV.read(surface)
  if not v or (v <= 0 and not (storage.evo and storage.evo[surface.name])) then
    local c = f.add { type = "flow", direction = "vertical" }
    c.style.horizontally_stretchable = true
    c.style.vertically_stretchable = true
    c.style.horizontal_align = "center"
    c.style.vertical_align = "center"
    local l = c.add { type = "label", caption = { "production-plus.evolution-none" } }
    l.style.font = "heading-2"
    l.style.font_color = CLR.LABEL
    st.evo_view = { none = true }
    return
  end

  add_camera(f, player, st, 4, "evolution", TG.TABLE_W)
  local g = st.graphs[4]
  g.unit = "%"
  g.descs = { { custom = true, evo = true, surface = surface.name, bkey = "evo|" .. surface.name, key = "evo", field = 1,
    sprite = pick_sprite("entity/small-biter", "item/biter-egg", "utility/questionmark") } }
  g.sig, g.dirty = "evo|" .. surface.name, true

  local view = { surface = surface.name, rows = {} }
  local cols = f.add { type = "flow", direction = "horizontal" }
  cols.style.padding = { 12, 24, 4, 24 }
  cols.style.horizontal_spacing = 24
  local HALF = math.floor((TG.TABLE_W - 48 - 24) / 2)

  -- left: evolution breakdown
  local left = cols.add { type = "flow", direction = "vertical" }
  left.style.width = HALF
  left.style.vertical_spacing = 8
  left.add { type = "label", style = "caption_label", caption = { "production-plus.evolution-heading" } }
  local t = left.add { type = "table", column_count = 3 }
  t.style.horizontal_spacing = 16
  t.style.vertical_spacing = 10
  t.style.column_alignments[3] = "right"
  local BAR_W = HALF - 200 - 90 - 32
  for _, r in ipairs(EV.ROWS) do
    local name = t.add { type = "label", caption = { "production-plus.evolution-" .. r.key } }
    name.style.width = 200
    local bar = t.add { type = "progressbar", value = 0 }
    bar.style.width = BAR_W
    bar.style.color = r.color
    local val = t.add { type = "label", caption = "" }
    val.style.width = 90
    val.style.horizontal_align = "right"
    view.rows[r.key] = { bar = bar, val = val }
  end
  local tl = t.add { type = "label", style = "caption_label", caption = { "production-plus.evolution-total" } }
  tl.style.width = 200
  t.add { type = "empty-widget" }
  local tv = t.add { type = "label", style = "caption_label", caption = "" }
  tv.style.width = 90
  tv.style.horizontal_align = "right"
  view.total = tv

  -- right: expansion, as seen by radar
  local right = cols.add { type = "flow", direction = "vertical" }
  right.style.width = HALF
  right.style.vertical_spacing = 10
  local rh = right.add { type = "flow", direction = "horizontal" }
  rh.add { type = "label", style = "caption_label", caption = { "production-plus.expansion" } }
  local sub = rh.add { type = "label", caption = { "production-plus.expansion-radar" } }
  sub.style.font_color = CLR.LABEL
  local function line(key)
    local fl = right.add { type = "flow", direction = "horizontal" }
    fl.style.vertical_align = "center"
    local k = fl.add { type = "label", caption = { "production-plus.expansion-" .. key } }
    k.style.width = 200
    k.style.font_color = { 0.75, 0.75, 0.75 }
    return fl, fl.add { type = "label", caption = "" }
  end
  local _, next_l = line("next")
  local _, party_l = line("party")
  local _, bases_l = line("bases")
  local lf, last_l = line("last")
  last_l.style.width = HALF - 200 - 140
  local mb = lf.add { type = "button", caption = { "production-plus.expansion-map" }, tags = { pp = "evo_map" },
    tooltip = { "production-plus.expansion-map-tooltip" } }
  mb.style.minimal_width = 0
  view.exp = { next = next_l, party = party_l, bases = bases_l, last = last_l, map = mb }

  EV.build_stages(f, st, surface, view)
  st.evo_view = view
end

function EV.refresh_expansion(player, view, e)
  local ex = view.exp
  if not ex then return end
  local x = storage.exp and storage.exp[player.force.name] and storage.exp[player.force.name][view.surface]
  local tick = game.tick
  if not (x and x.seen) then
    ex.next.caption = { "production-plus.expansion-waiting" }
  else
    local cd = EV.cooldown(e) or x.cooldown
    local left = cd and (x.seen + cd - tick)
    if not left then
      ex.next.caption = "?"
    elseif left > 0 then
      ex.next.caption = { "production-plus.expansion-in", fmt_duration(left / 60) }
    else
      ex.next.caption = { "production-plus.expansion-due" }
    end
  end
  ex.party.caption = (x and x.party) and { "production-plus.expansion-party-n", x.party } or { "production-plus.expansion-none-seen" }
  local hour = 0
  for i = #(x and x.bases or {}), 1, -1 do
    if tick - x.bases[i].tick <= 216000 then hour = hour + 1 else break end
  end
  ex.bases.caption = { "production-plus.expansion-bases-n", hour, x and x.total or 0 }
  local lastb = x and x.bases[#x.bases]
  ex.last.caption = lastb and { "production-plus.expansion-ago", fmt_duration((tick - lastb.tick) / 60) } or { "production-plus.expansion-none-seen" }
  ex.map.enabled = lastb ~= nil
end

function EV.refresh(player, st)
  local view = st.evo_view
  if view and view.vul then return EV.vul_refresh(player, st) end
  if view and view.gb then return GB.enemy_refresh(player, st) end
  if view and view.en then return GB.en_refresh(player, st) end
  if not view or view.none or not (view.total and view.total.valid) then return end
  local surface = game.surfaces[view.surface]
  if not surface then return end
  local parts, sum = {}, 0
  for _, r in ipairs(EV.ROWS) do
    parts[r.key] = EV.read(surface, r.key) or 0
    sum = sum + parts[r.key]
  end
  for _, r in ipairs(EV.ROWS) do
    local row = view.rows[r.key]
    local share = sum > 0 and parts[r.key] / sum or 0
    row.bar.value = share
    row.val.caption = string.format("%.1f%%", share * 100)
  end
  local e = EV.read(surface) or 0
  view.total.caption = string.format("%.1f%%", e * 100)
  EV.refresh_expansion(player, view, e)
  EV.refresh_stages(view, e)
end

---------------------------------------------------------------------------
-- Spoilage and Agriculture tabs, and the Enemy tab on spore planets (0.4.0).
-- Spoiling isn't in the game's statistics, so a background scan looks at the spoilable
-- items in chests, belts, hands and machines and records estimates the graphs can read
-- like the game's own statistics.
---------------------------------------------------------------------------

GB.KINDS = { spoilage = true, agriculture = true }
function GB.is(kind) return GB.KINDS[kind] == true end
GB.SCALES = { "ten_minutes", "one_hour", "ten_hours", "fifty_hours", "two_hundred_fifty_hours", "one_thousand_hours" }
GB.KEEP = SAMPLES + SMOOTH + GROUP + 4
GB.OPEN = 15              -- entities scanned per tick on the planet a tab shows (~0.3 ms)
GB.TRICKLE = 2            -- entities per tick for the other planets together, while nobody looks
GB.RELIST = 18000         -- ticks between rebuilding a surface's entity list (5 min)
GB.FIND = 18001           -- ticks between looking for new surfaces to scan
GB.P0 = 1800              -- expected scan pass length before the first pass has finished
GB.TYPES = { "container", "logistic-container", "assembling-machine", "furnace", "lab", "rocket-silo", "inserter",
  "transport-belt", "underground-belt", "splitter", "loader", "loader-1x1", "linked-belt", "lane-splitter",
  "cargo-wagon", "agricultural-tower", "car", "spider-vehicle", "cargo-landing-pad", "space-platform-hub",
  "reactor", "boiler", "burner-generator", "mining-drill" }
GB.BELT = { ["transport-belt"] = true, ["underground-belt"] = true, splitter = true, loader = true, ["loader-1x1"] = true,
  ["linked-belt"] = true, ["lane-splitter"] = true }
GB.CRAFT = { ["assembling-machine"] = true, furnace = true, lab = true, ["rocket-silo"] = true }
GB.BURN = { reactor = true, boiler = true, ["burner-generator"] = true, ["mining-drill"] = true, car = true }
GB.STATE = { ok = { 0.45, 0.85, 0.35 }, warn = { 0.95, 0.78, 0.25 }, bad = { 1, 0.42, 0.36 }, idle = { 0.6, 0.6, 0.6 } }

function GB.data()
  storage.gb = storage.gb or {}
  local d = storage.gb
  d.vs = d.vs or {}
  d.jobs = d.jobs or {}
  d.order = d.order or {}
  d.th = d.th or {}
  d.idle = d.idle or {}
  d.sp = d.sp or {}
  return d
end

-- Entity types this game has (find_entities_filtered refuses unknown ones).
function GB.types()
  if not GB.types_c then
    local have = {}
    for _, p in pairs(prototypes.entity) do have[p.type] = true end
    GB.types_c = {}
    for _, t in ipairs(GB.TYPES) do if have[t] then GB.types_c[#GB.types_c + 1] = t end end
  end
  return GB.types_c
end

-- Spoil time of an item (normal quality), 0 if it doesn't spoil.
function GB.life(name)
  GB.life_c = GB.life_c or {}
  local v = GB.life_c[name]
  if v == nil then
    v = 0
    pcall(function()
      local p = prototypes.item[name]
      if p then v = p.get_spoil_ticks() or 0 end
    end)
    GB.life_c[name] = v
  end
  return v
end

function GB.key(force, surface) return force.name .. "|" .. surface.name end

-- What an item turns into when it spoils (an item that doesn't spoil itself), or nil.
function GB.result_of(name)
  GB.res_c = GB.res_c or {}
  local v = GB.res_c[name]
  if v == nil then
    v = false
    pcall(function()
      local r = prototypes.item[name].spoil_result
      if r and GB.life(r.name) <= 0 then v = r.name end
    end)
    GB.res_c[name] = v
  end
  return v or nil
end

---------------------------------------------------------------------------
-- Recorded series, read like LuaFlowStatistics
---------------------------------------------------------------------------

function GB.rec(fkey, kind)
  local d = GB.data()
  local f = d.vs[fkey]
  if not f then f = {}; d.vs[fkey] = f end
  local r = f[kind]
  if not r then r = { tot = {}, r = {}, fr = {}, seen = {} }; f[kind] = r end
  return r
end

-- Drop samples that fell out of the window (rings can have gaps).
function GB.prune(s, m)
  local lo = m - GB.KEEP
  local from = s.lo or lo
  if lo - from > GB.KEEP then
    for k in pairs(s) do if type(k) == "number" and k < lo then s[k] = nil end end
  else
    for k = from, lo - 1 do s[k] = nil end
  end
  s.lo = lo
end

function GB.vs_add(fkey, kind, name, amount, tick)
  local rec = GB.rec(fkey, kind)
  rec.tot[name] = (rec.tot[name] or 0) + amount
  for _, key in ipairs(GB.SCALES) do
    local per = TICKS_PER_SAMPLE[key]
    local m = math.floor(tick / per)
    local ring = rec.r[key]
    if not ring then ring = {}; rec.r[key] = ring end
    local s = ring[name]
    if not s then s = {}; ring[name] = s end
    s[m] = (s[m] or 0) + amount
    if s.lo ~= m - GB.KEEP then GB.prune(s, m) end
  end
end

-- Freshness at use: one entry per finished scan pass, kept per sample as { sum, count }.
function GB.fr_add(fkey, name, sum, n, tick)
  local rec = GB.rec(fkey, "spoilage")
  rec.seen[name] = true
  for _, key in ipairs(GB.SCALES) do
    local per = TICKS_PER_SAMPLE[key]
    local m = math.floor(tick / per)
    local ring = rec.fr[key]
    if not ring then ring = {}; rec.fr[key] = ring end
    local s = ring[name]
    if not s then s = {}; ring[name] = s end
    local v = s[m]
    if v then v[1], v[2] = v[1] + sum, v[2] + n else s[m] = { sum, n } end
    if s.lo ~= m - GB.KEEP then GB.prune(s, m) end
  end
end

function GB.pkey(idx)
  if not GB.pk then
    GB.pk = {}
    for k, v in pairs(defines.flow_precision_index) do GB.pk[v] = k end
  end
  return GB.pk[idx]
end

-- One recorded count: a sample (sidx 1 = the one in progress) or the whole window.
function GB.vs_read(rec, name, pidx, sidx)
  local key = GB.pkey(pidx) or "ten_minutes"
  local n_win = SAMPLES
  if key == "five_seconds" then key, n_win = "ten_minutes", 3
  elseif key == "one_minute" then key, n_win = "ten_minutes", 30 end
  local per = TICKS_PER_SAMPLE[key]
  local ring = rec.r[key]
  local s = ring and ring[name]
  if not s then return 0 end
  local m = math.floor(game.tick / per)
  if sidx then return s[m - sidx + 1] or 0 end
  local sum = 0
  for k = m - n_win + 1, m do sum = sum + (s[k] or 0) end
  return sum
end

-- Statistics for a Spoilage or Agriculture tab: "input" is what the mod recorded (rotted,
-- harvested), "output" is the game's own consumption of the item (all qualities).
function GB.stats(force, surface, kind)
  local rec = GB.rec(GB.key(force, surface), kind)
  local real = force.get_item_production_statistics(surface)
  local names = {}
  for n in pairs(rec.tot) do names[n] = 1 end
  for n in pairs(rec.seen) do names[n] = 1 end
  local o = { input_counts = names, output_counts = names }
  local function each_q(fn)
    local s = 0
    for q in pairs(prototypes.quality) do s = s + fn(q) end
    return s
  end
  function o.get_input_count(name) return rec.tot[name] or 0 end
  function o.get_output_count(name)
    return each_q(function(q) return real.get_output_count({ name = name, quality = q }) end)
  end
  function o.get_flow_count(a)
    if a.category == "output" then
      return each_q(function(q)
        return real.get_flow_count { name = { name = a.name, quality = q }, category = "output",
          precision_index = a.precision_index, sample_index = a.sample_index, count = true }
      end)
    end
    return GB.vs_read(rec, a.name, a.precision_index, a.sample_index)
  end
  return o
end

-- Item statistics for the Items tab, plus what rotting makes (0.4.0). The game doesn't record
-- items made by spoiling (spoilage, ore from bacteria, ...), so for spoil results the game shows
-- no production for, the scan's estimate is added as normal-quality production. Items the game
-- does record are passed through untouched. st.est lists the names that got an estimate.
function GB.item_stats(force, surface, st)
  local real = force.get_item_production_statistics(surface)
  local res = storage.gb and storage.gb.res
  if not res or not next(res) then return real end
  local rec = GB.rec(GB.key(force, surface), "spoilage")
  local est = {}
  for name in pairs(res) do
    if prototypes.item[name] and (rec.tot[name] or 0) > 0 then
      local ok, n = pcall(function() return real.get_input_count({ name = name, quality = "normal" }) end)
      if ok and (n or 0) == 0 then est[name] = true end
    end
  end
  if not next(est) then return real end
  st.est = st.est or {}
  for name in pairs(est) do st.est[name] = true end
  local o = {}
  local inq = {}
  for q, names in pairs(real.input_quality_counts) do
    local t = {}
    for n, c in pairs(names) do t[n] = c end
    inq[q] = t
  end
  inq.normal = inq.normal or {}
  for name in pairs(est) do inq.normal[name] = (inq.normal[name] or 0) + (rec.tot[name] or 0) end
  o.input_quality_counts = inq
  o.output_quality_counts = real.output_quality_counts
  o.input_counts, o.output_counts = real.input_counts, real.output_counts
  local function hit(id)
    local n = type(id) == "table" and id.name or id
    local q = type(id) == "table" and id.quality or "normal"
    if type(q) == "table" then q = q.name end
    return est[n] and (q == nil or q == "normal") and n or nil
  end
  function o.get_input_count(id)
    local n = hit(id)
    return real.get_input_count(id) + (n and (rec.tot[n] or 0) or 0)
  end
  function o.get_output_count(id) return real.get_output_count(id) end
  function o.get_flow_count(a)
    local v = real.get_flow_count(a)
    local n = a.category == "input" and hit(a.name)
    if n then v = v + GB.vs_read(rec, n, a.precision_index, a.sample_index) end
    return v
  end
  return o
end

function GB.est_row(st, r)
  return st.kind == "items" and st.est ~= nil and st.est[r.name] == true
    and (r.quality == nil or r.quality == "normal") or false
end

-- The fkey of what a window shows.
function GB.fkey_st(st)
  local p = st.pidx and game.get_player(st.pidx)
  if not p then return nil end
  local s = resolve_surface(p, st) or p.surface
  return GB.key(p.force, s), p, s
end

-- Graph buffer for the Fresh at use column: freshness % per sample.
function GB.read_fresh(st, desc, b, n)
  local fkey = GB.fkey_st(st)
  local rec = fkey and GB.rec(fkey, "spoilage")
  local ring = rec and rec.fr[graph_key(st)]
  local s = ring and ring[desc.name]
  b.data = {}
  if s then
    for m = n - SAMPLES - SMOOTH - GROUP, n do
      local v = s[m]
      if v and v[2] > 0 then b.data[m] = { v[1] / v[2] * 100 } end
    end
  end
  b.head = n
end

-- Fresh at use from the last finished pass (0..1), or nil.
function GB.fresh(st, name)
  local fkey = GB.fkey_st(st)
  local job = fkey and GB.data().jobs[fkey]
  local it = job and job.last and job.last.items[name]
  if it and it.fn > 0 then return it.fs / it.fn end
  return nil
end

-- Columns view value of a row in a panel (Spoilage shows % in its 2nd and 3rd columns).
function KIND.pval(st, r, panel)
  if st and st.kind == "spoilage" then
    if panel == "consumption" then
      local f = GB.fresh(st, r.name)
      return f and f * 100 or -1
    elseif panel == "net" then
      local t = (r.p or 0) + (r.c or 0)
      return t > 0 and (r.p or 0) / t * 100 or 0
    end
    return r.p
  end
  if panel == "production" then return r.p elseif panel == "consumption" then return r.c end
  return math.abs(r.net)
end

-- Spoilage cells: Fresh at use and Waste show percentages.
function GB.cell(sh, st, r, panel, hl, set_caption, set_font)
  local v = KIND.pval(st, r, panel)
  local text, col
  if panel == "consumption" then
    if v < 0 then text, col = "—", CLR.COLOR_GREY
    else
      text = string.format("%d%%", math.floor(v + 0.5))
      col = v >= 80 and CLR.COLOR_GREEN or (v >= 50 and { 1, 0.8, 0.3 } or CLR.COLOR_RED)
    end
  else
    text = string.format("%.1f%%", v)
    col = v < 2 and CLR.COLOR_GREEN or (v < 8 and { 1, 0.8, 0.3 } or CLR.COLOR_RED)
  end
  local bv = math.max(0, math.min(1, v / 100))
  bv = math.floor(bv * 200 + 0.5) / 200
  if sh.bv ~= bv then sh.bv = bv; sh.bar.value = bv end
  set_caption(sh, "cap", sh.l, text)
  if hl[r.key] == true then
    set_font(sh, "fc", sh.l, CLR.SELECTED_TEXT, -1)
  else
    set_font(sh, "fc", sh.l, col, (v < 0 and 9) or (col == CLR.COLOR_GREEN and 7) or (col == CLR.COLOR_RED and 8) or 6)
  end
end

-- Which rows a Spoilage column lists, and in what order.
function GB.panel_list(st, panel, rows)
  local list = {}
  if panel == "consumption" then
    for _, r in ipairs(rows) do if KIND.pval(st, r, panel) >= 0 then list[#list + 1] = r end end
    table.sort(list, function(a, b) return KIND.pval(st, a, panel) < KIND.pval(st, b, panel) end)
  elseif panel == "net" then
    local res = GB.data().res or {}
    for _, r in ipairs(rows) do if r.pn > EPS and not res[r.name] then list[#list + 1] = r end end
    table.sort(list, function(a, b) return KIND.pval(st, a, panel) > KIND.pval(st, b, panel) end)
  else
    for _, r in ipairs(rows) do if r.pn > EPS then list[#list + 1] = r end end
    table.sort(list, function(a, b) return a.p > b.p end)
  end
  return list
end

function GB.titles(kind)
  if kind == "spoilage" then return { "production-plus.gb-rotted" }, { "production-plus.gb-fresh" }, { "production-plus.gb-waste" } end
  return { "production-plus.gb-harvested" }, { "production-plus.gb-used" }, { "production-plus.net" }
end

---------------------------------------------------------------------------
-- Background scan
---------------------------------------------------------------------------

function GB.new_acc() return { items = {}, hot = {}, rec = {}, made = {}, n = 0, where = {}, wi = {} } end

function GB.find_jobs()
  local d = GB.data()
  local types = GB.types()
  if #types == 0 then return end
  local keep = {}
  for _, force in pairs(game.forces) do
    if #force.players > 0 then
      for _, s in pairs(game.surfaces) do
        if s.valid and s.name ~= GRAPH_SURFACE then
          local key = GB.key(force, s)
          keep[key] = true
          if not d.jobs[key] then
            local ok, n = pcall(function() return s.count_entities_filtered { force = force, type = types, limit = 1 } end)
            if ok and n and n > 0 then
              d.jobs[key] = { key = key, force = force.name, surface = s.name, list = {}, i = 1, built = -1e9, acc = GB.new_acc(), t0 = game.tick }
            end
          end
        end
      end
    end
  end
  d.order = {}
  for key in pairs(d.jobs) do
    if keep[key] then d.order[#d.order + 1] = key else d.jobs[key] = nil end
  end
  table.sort(d.order)
end

function GB.relist(job)
  local s, f = game.surfaces[job.surface], game.forces[job.force]
  job.list = {}
  if s and f then
    job.mode = GB.sp_mode(f, s)
    if job.mode == "import" then
      -- only receives spoilables: storage, landing pads, the machines and labs that use them,
      -- and the belts near labs and landing pads (not every belt on the planet)
      local types = {}
      for _, t in ipairs(GB.types()) do if not GB.BELT[t] then types[#types + 1] = t end end
      local ok, list = pcall(function() return s.find_entities_filtered { force = f, type = types } end)
      if ok and list then job.list = list end
      local seen, btypes = {}, {}
      for t in pairs(GB.BELT) do btypes[#btypes + 1] = t end
      local hubs = 0
      for _, e in ipairs(job.list) do
        if (e.type == "lab" or e.type == "cargo-landing-pad") and hubs < 400 then
          hubs = hubs + 1
          local p = e.position
          pcall(function()
            for _, b in ipairs(s.find_entities_filtered { force = f, type = btypes, area = { { p.x - 8, p.y - 8 }, { p.x + 8, p.y + 8 } } }) do
              local un = b.unit_number
              if un and not seen[un] then seen[un] = true; job.list[#job.list + 1] = b end
            end
          end)
        end
      end
    elseif job.mode ~= "none" then
      local ok, list = pcall(function() return s.find_entities_filtered { force = f, type = GB.types() } end)
      if ok and list then job.list = list end
    end
    -- "none": nothing spoilable made or used here, nothing to scan (looked at again at the next relist)
  end
  job.built, job.i = game.tick, 1
end

-- Items that spoil (normal quality), cached.
function GB.spoilables()
  if not GB.spoil_c then
    GB.spoil_c = {}
    for name, p in pairs(prototypes.item) do
      local ok, t = pcall(function() return p.get_spoil_ticks() end)
      if ok and t and t > 0 then GB.spoil_c[name] = t end
    end
  end
  return GB.spoil_c
end

-- What spoilage means on a surface: "make" (spoilables are made here), "import" (they're only
-- used or stored here), "platform", or "none". From the last hour of production; cached 1 min.
function GB.sp_mode(force, surface)
  if surface.platform then return "platform" end
  local d = GB.data()
  d.mode = d.mode or {}
  local key = GB.key(force, surface)
  local c = d.mode[key]
  if c and game.tick - c.t < 3600 then return c.mode end
  local mode = "none"
  pcall(function()
    local stats = force.get_item_production_statistics(surface)
    local idx = defines.flow_precision_index.one_hour
    local used = false
    for name in pairs(GB.spoilables()) do
      local o = stats.get_flow_count { name = name, category = "output", precision_index = idx, count = true }
      if o and o > 0 then mode = "make" break end
      if not used then
        local i = stats.get_flow_count { name = name, category = "input", precision_index = idx, count = true }
        if i and i > 0 then used = true end
      end
    end
    if mode == "none" and used then mode = "import" end
  end)
  if mode == "none" then
    -- stored here but not used: still worth showing
    local job = d.jobs[key]
    local last = job and job.last
    if last then for _ in pairs(last.items or {}) do mode = "import" break end end
  end
  d.mode[key] = { t = game.tick, mode = mode }
  return mode
end

function GB.role(t, i)
  local d = defines.inventory
  if GB.CRAFT[t] then
    if i == d.fuel then return "fuel" end
    if i == d.assembling_machine_input or i == d.furnace_source or i == d.lab_input then return "input" end
    return "store"
  end
  if GB.BURN[t] and i == d.fuel then return "fuel" end
  return "store"
end

function GB.stack(job, e, s, role, busy)
  local name = s.name
  if GB.life(name) <= 0 then return end
  local n = s.count
  local sp, stick = s.spoil_percent or 0, s.spoil_tick or 0
  local now = game.tick
  local left = stick - now
  local a = job.acc
  local it = a.items[name]
  if not it then
    it = { stock = 0, f1 = 0, f5 = 0, f10 = 0, fs = 0, fn = 0, worst = 1, rot = 0 }
    a.items[name] = it
  end
  it.stock = it.stock + n
  if e.type == "cargo-landing-pad" then
    -- freshness on landing (what's in the pad)
    it.ls, it.ln = (it.ls or 0) + (1 - sp) * n, (it.ln or 0) + n
  end
  if left < 3600 then it.f1 = it.f1 + n end
  if left < 18000 then it.f5 = it.f5 + n end
  if left < 36000 then it.f10 = it.f10 + n end
  local fresh = 1 - sp
  if role ~= "store" then
    it.fs, it.fn = it.fs + fresh * n, it.fn + n
    if fresh < it.worst then it.worst = fresh end
  end
  -- due to spoil before this place is looked at again (a busy machine uses its inputs first)
  if left <= (job.P or GB.P0) and not (role ~= "store" and busy) then
    it.rot = it.rot + n
    -- where it sits: belts, storage, machine inputs or inserter hands
    local cat = GB.BELT[e.type] and "belt" or (e.type == "inserter" and "hand") or ((role == "input" or role == "fuel") and "machine") or "store"
    a.where[cat] = (a.where[cat] or 0) + n
    a.wi[cat] = a.wi[cat] or {}
    a.wi[cat][name] = (a.wi[cat][name] or 0) + n
    -- counted at the tick it spoils: a slow pass spreads over the time it covers
    local at = now + math.max(0, left)
    GB.vs_add(job.key, "spoilage", name, n, at)
    -- what the rot leaves behind (spoilage has no production statistics of its own)
    local res = GB.result_of(name)
    if res then
      GB.vs_add(job.key, "spoilage", res, n, at)
      a.made[res] = (a.made[res] or 0) + n
      GB.data().res = GB.data().res or {}
      GB.data().res[res] = true
    end
    local un = e.unit_number or 0
    local h = a.hot[un]
    if not h then
      local p = e.position
      h = { x = p.x, y = p.y, type = e.type, ename = e.name, items = {} }
      a.hot[un] = h
    end
    h.items[name] = (h.items[name] or 0) + n
  end
end

function GB.scan_entity(job, e, slots)
  local t = e.type
  if GB.BELT[t] then
    for li = 1, e.get_max_transport_line_index() do
      local line = e.get_transport_line(li)
      if #line > 0 then
        for _, it in ipairs(line.get_detailed_contents()) do
          local s = it.stack
          if s and s.valid_for_read then GB.stack(job, e, s, "store", false) end
        end
      end
    end
    return 0
  end
  if t == "inserter" then
    local s = e.held_stack
    if s and s.valid_for_read then GB.stack(job, e, s, "store", false) end
    return 0
  end
  local busy
  if GB.CRAFT[t] or GB.BURN[t] then
    busy = e.status == defines.entity_status.working
    if busy and GB.CRAFT[t] and t ~= "lab" then
      local ok, r = pcall(e.get_recipe)
      if ok and r then job.acc.rec[r.name] = (job.acc.rec[r.name] or 0) + 1 end
    end
  end
  return GB.scan_invs(job, e, busy, 1, 1, slots)
end

-- Has inventory inv anything that spoils? (one call to the game, no slot-by-slot read)
function GB.has_spoilable(inv)
  for _, it in ipairs(inv.get_contents()) do
    if GB.life(it.name) > 0 then return true end
  end
  return false
end

-- Reads entity e's inventories from inventory i, slot k on, at most `slots` slots. Returns the
-- slots it read; when the budget runs out mid-inventory the place is kept in job.pend and the
-- next tick carries on from there (a 2000-slot warehouse is read over several ticks).
function GB.scan_invs(job, e, busy, i, k, slots)
  local used = 0
  local t = e.type
  for ii = i, e.get_max_inventory_index() do
    local inv = e.get_inventory(ii)
    if inv and not inv.is_empty() and (ii == i and k > 1 or GB.has_spoilable(inv)) then
      local role = GB.role(t, ii)
      local n = #inv
      local kk = (ii == i) and k or 1
      local stop = math.min(n, kk + math.max(1, slots - used) - 1)
      for s_i = kk, stop do
        local s = inv[s_i]
        if s.valid_for_read then GB.stack(job, e, s, role, busy) end
      end
      used = used + (stop - kk + 1)
      local bp = GB.bg_prof
      if bp.on then
        bp.slots = (bp.slots or 0) + (stop - kk + 1)
        if n > (bp.big or 0) then bp.big, bp.big_name = n, e.name end
      end
      if stop < n then
        job.pend = { e = e, busy = busy, i = ii, k = stop + 1 }
        return used
      end
    end
  end
  job.pend = nil
  return used
end

function GB.pass_end(job)
  local now = game.tick
  local a = job.acc
  job.P = math.max(60, now - (job.t0 or now))
  local any = false
  for name, it in pairs(a.items) do
    any = true
    if it.fn > 0 then GB.fr_add(job.key, name, it.fs, it.fn, now) end
  end
  job.last = { t = now, P = job.P, items = a.items, hot = a.hot, rec = a.rec, made = a.made, n = #job.list, where = a.where, wi = a.wi, mode = job.mode, slow = a.slow }
  job.quiet = (not any) and ((job.quiet or 0) + 1) or 0
  job.acc, job.t0 = GB.new_acc(), now
  if now - (job.built or -1e9) >= GB.RELIST then job.relist_due = true end
  job.i = 1
end

-- Work per tick: `budget` entities, or the same time spent reading slots (GB.SLOT_COST slots
-- count as one entity).
GB.SLOT_COST = 8
function GB.job_step(job, budget)
  if budget < GB.OPEN then job.acc.slow = true end
  if not job.list or job.relist_due or (#job.list == 0 and game.tick - (job.built or -1e9) >= GB.RELIST) then
    if job.pend then
      -- finish the big inventory first
    elseif not GB.rare() then
      return   -- another rare job had this tick: rebuild the list next tick
    else
      job.relist_due = nil
      GB.prof("  spoilage relist", GB.relist, job)
    end
  end
  local list = job.list
  local work = budget * GB.SLOT_COST
  -- a big inventory left half read last tick
  local p = job.pend
  if p then
    if p.e.valid then
      local ok, used = pcall(GB.scan_invs, job, p.e, p.busy, p.i, p.k, work)
      if not ok then job.err, job.pend = used, nil end
      work = work - (ok and used or 0)
      if job.pend then return end
    else
      job.pend = nil
    end
  end
  local i = job.i or 1
  while work > 0 and i <= #list do
    local e = list[i]
    i = i + 1
    work = work - GB.SLOT_COST
    if e and e.valid then
      local ok, used = GB.prof("  spoilage entities", pcall, GB.scan_entity, job, e, math.max(GB.SLOT_COST, work))
      if not ok then job.err, job.pend = used, nil
      else work = work - (used or 0) end
      if job.pend then break end
    end
  end
  job.i = i
  if job.i > #list and not job.pend then GB.pass_end(job) end
end

function GB.tick(tick)
  local d = GB.data()
  if tick % GB.FIND == 0 or not d.found then d.find_due = true end
  if d.find_due and GB.rare() then
    d.find_due, d.found = nil, true
    GB.prof("  spoilage find surfaces", GB.find_jobs)
  end
  local n = #d.order
  if n == 0 then return end
  -- the planet a Spoilage / Agriculture tab shows: the open rate
  local w = GB.W.spoil
  for key in pairs(w) do
    local job = d.jobs[key]
    if job then GB.job_step(job, GB.OPEN) end
  end
  -- every other planet: one per tick, in turn, at the trickle rate; planets with nothing
  -- spoiling get one turn in eight
  for _ = 1, n do
    d.rr = (d.rr or 0) % n + 1
    local key = d.order[d.rr]
    local job = d.jobs[key]
    if job and not w[key] then
      if (job.quiet or 0) < 2 then GB.job_step(job, GB.TRICKLE) break end
      job.skip = ((job.skip or 0) + 1) % 8
      if job.skip == 0 then GB.job_step(job, GB.TRICKLE) break end
    end
  end
end

-- Harvests (agricultural towers), recorded for the Agriculture tab and per tower.
function GB.on_harvest(e)
  local tower = e.tower
  if not (tower and tower.valid and e.buffer and e.buffer.valid) then return end
  local d = GB.data()
  local key = GB.key(tower.force, tower.surface)
  local total = 0
  for _, it in ipairs(e.buffer.get_contents()) do
    GB.vs_add(key, "agriculture", it.name, it.count, e.tick or game.tick)
    total = total + it.count
  end
  local un = tower.unit_number
  if un then
    local m = math.floor(game.tick / 3600)
    local th = d.th[un]
    if not th then th = {}; d.th[un] = th end
    th[m] = (th[m] or 0) + total
    th[m - 10] = nil
  end
end

-- Items a tower harvested per minute over the last 10 minutes.
function GB.tower_rate(un)
  local th = GB.data().th[un]
  if not th then return 0 end
  local m = math.floor(game.tick / 3600)
  local s = 0
  for k = m - 9, m do s = s + (th[k] or 0) end
  return s / 10
end

---------------------------------------------------------------------------
-- Table views: shared bits
---------------------------------------------------------------------------

function GB.kill(list)
  for _, o in ipairs(list or {}) do pcall(function() if o.valid then o.destroy() end end) end
end

function GB.clear_marks(st)
  GB.kill(st.gb_marks)
  st.gb_marks = nil
end

-- A minimap in a frame exactly w x h, lined up with a region of the same height beside it.
function GB.map_frame(parent, surface_index, w, h, extra)
  local mf = parent.add { type = "frame", style = "inside_shallow_frame" }
  mf.style.width = w
  mf.style.height = h
  mf.style.padding = 0
  local spec = { type = "minimap", surface_index = surface_index }
  for k, v in pairs(extra or {}) do spec[k] = v end
  local mm = mf.add(spec)
  mm.style.width = w - 4
  mm.style.minimal_height = 64
  mm.style.vertically_stretchable = true
  mm.style.vertically_squashable = false
  return mm
end

-- A minimap fitted to a box { x1, y1, x2, y2 }.
function GB.fit(mm, box, player, w, h)
  if not (mm and mm.valid and box) then return end
  local sc = player.display_scale or 1
  local tw, th = math.max(box[3] - box[1], 24), math.max(box[4] - box[2], 24)
  mm.position = { (box[1] + box[3]) / 2, (box[2] + box[4]) / 2 }
  mm.zoom = math.max(0.05, math.min(6, math.min(w * sc / tw, h * sc / th) / 1.2))
end

-- A camera framing box { x1, y1, x2, y2 } (a tile is 32 px at zoom 1), with a margin.
function GB.fit_cam(cam, box, w, h)
  if not (cam and cam.valid and box) then return end
  local tw, th = math.max(box[3] - box[1], 16), math.max(box[4] - box[2], 16)
  cam.position = { (box[1] + box[3]) / 2, (box[2] + box[4]) / 2 }
  cam.zoom = math.max(0.03, math.min(2, math.min(w / (tw * 32), h / (th * 32)) / 1.15))
end

function GB.mark(st, fn, args)
  local ok, o = pcall(fn, args)
  if ok and o then st.gb_marks = st.gb_marks or {}; st.gb_marks[#st.gb_marks + 1] = o end
end

function GB.fmt_dur(ticks)
  local s = math.max(0, math.floor(ticks / 60))
  if s >= 3600 then return string.format("%dh %02dm", math.floor(s / 3600), math.floor(s % 3600 / 60)) end
  if s >= 60 then return string.format("%dm %02ds", math.floor(s / 60), s % 60) end
  return string.format("%ds", s)
end

function GB.item_name(name)
  local p = prototypes.item[name]
  return p and p.localised_name or name
end

function GB.ent_name(name)
  local p = prototypes.entity[name]
  return p and p.localised_name or name
end

function GB.tile(row, label, value, color, tip)
  local f = row.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = tip }
  f.style.width = GB.TILE_W
  f.style.padding = { 4, 8 }
  local l = f.add { type = "label", caption = label, tooltip = tip }
  l.style.font_color = CLR.LABEL
  local v = f.add { type = "label", caption = value, tooltip = tip }
  v.style.font = "heading-2"
  if color then v.style.font_color = color end
end

function GB.caption(parent, text, hint)
  local h = parent.add { type = "flow", direction = "horizontal" }
  h.style.vertical_align = "center"
  h.style.horizontal_spacing = 8
  h.add { type = "label", style = "caption_label", caption = text }
  if hint then
    local l = h.add { type = "label", caption = hint }
    l.style.font_color = CLR.LABEL
  end
  return h
end

-- Progress bar coloured by how bad a share (0..1) is.
function GB.bar(parent, v, w, good_low)
  local b = parent.add { type = "progressbar", value = math.max(0, math.min(1, v)) }
  b.style.width = w
  local bad = good_low and v or (1 - v)
  b.style.color = bad < 0.5 and GB.STATE.ok or (bad < 0.8 and GB.STATE.warn or GB.STATE.bad)
  return b
end

function GB.region(parent, name, w, h, scroll)
  local f = parent.add { type = "frame", style = "inside_shallow_frame", direction = "vertical", name = name }
  f.style.width = w
  f.style.height = h
  f.style.padding = 8
  if scroll then
    local sp = f.add { type = "scroll-pane", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
    sp.style.vertically_stretchable = true
    sp.style.horizontally_stretchable = true
    return sp
  end
  return f
end

-- Merge a recorded region into its element (keeps scroll positions).
function GB.put(view, name, el, build)
  if not (el and el.valid) then return end
  local rec = LG.rec2({})
  build(rec)
  view.sigs[name] = view.sigs[name] or {}
  LG.merge(el, rec, view.sigs[name])
end

function GB.build(parent, player, st)
  GB.clear_marks(st)
  local surface = resolve_surface(player, st) or player.surface
  local f = parent.add { type = "frame", name = "pp_panel_table", direction = "vertical", style = "inside_deep_frame" }
  f.style.width = TG.TABLE_W
  f.style.height = TG.TABLE_H
  f.style.padding = { 4, 8, 8, 8 }
  local view = { kind = st.kind, surface = surface.name, sigs = {}, el = {} }
  st.gb_view = view
  GB.TILE_W = math.floor((TG.TABLE_W - 16 - 3 * 8) / 4)
  local h = f.add { type = "flow", direction = "horizontal" }
  h.style.vertical_align = "center"
  h.style.height = 36
  h.style.horizontal_spacing = 8
  h.add { type = "label", style = "caption_label", caption = { "production-plus.gb-title-" .. st.kind, surface_caption(surface) } }
  local sub = h.add { type = "label", caption = "" }
  sub.style.font_color = CLR.LABEL
  view.el.sub = sub
  local push = h.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  local W = TG.TABLE_W - 16
  local H = TG.TABLE_H - 48
  if st.kind == "spoilage" then GB.sp_layout(f, player, st, view, W, H)
  else GB.ag_layout(f, player, st, view, W, H) end
end

function GB.refresh(player, st)
  local view = st.gb_view
  if not view then return end
  local ok, err = pcall(function()
    if view.kind == "spoilage" then GB.sp_refresh(player, st, view)
    else GB.ag_refresh(player, st, view) end
  end)
  if not ok then view.err = err; log("production-plus: " .. tostring(err)) end
end

---------------------------------------------------------------------------
-- Spoilage: Table view
---------------------------------------------------------------------------

-- The page depends on what spoilage means here: a planet that makes spoilables (where in the
-- base they rot, the chain), one that only receives them (how fresh they arrive, how long they
-- wait), a space platform (what rots on the way), or nothing at all. Platforms bringing
-- spoilables show on every page.
function GB.sp_layout(f, player, st, view, W, H)
  local surface = game.surfaces[view.surface]
  view.mode = GB.sp_mode(player.force, surface)
  view.W = W
  local bh = 52
  view.el.banner = GB.region(f, "gb_banner", W, bh)
  local rest = H - bh - 8
  if view.mode == "none" then
    view.el.transit = GB.region(f, "gb_transit", W, rest, true)
    view.el.transit.parent.style.top_margin = 8
    GB.sp_refresh(player, st, view)
    return
  end
  local midh
  if view.mode == "make" then
    local tr = f.add { type = "flow", direction = "horizontal" }
    tr.style.horizontal_spacing = 8
    tr.style.top_margin = 8
    local tw = math.floor((W - 24) / 4)
    view.el.tiles = {}
    for _, k in ipairs({ "belt", "store", "machine", "hand" }) do
      local fr = tr.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = { "production-plus.sp-w-" .. k .. "-tooltip" } }
      fr.style.width = tw
      fr.style.padding = { 4, 10 }
      local top = fr.add { type = "flow", direction = "horizontal" }
      local l = top.add { type = "label", caption = { "production-plus.sp-w-" .. k } }
      l.style.font_color = CLR.LABEL
      local p = top.add { type = "empty-widget" }
      p.style.horizontally_stretchable = true
      local v = top.add { type = "label", caption = "…" }
      v.style.font = "default-bold"
      local bar = fr.add { type = "progressbar", value = 0 }
      bar.style.width = tw - 20
      bar.style.height = 8
      bar.style.bar_width = 8
      local note = fr.add { type = "label", caption = "" }
      note.style.font_color = { 0.78, 0.78, 0.78 }
      view.el.tiles[k] = { value = v, bar = bar, note = note }
    end
    rest = rest - 70 - 8
    midh = 150
  else
    midh = math.floor(rest * 0.45)
  end
  local mid = f.add { type = "flow", direction = "horizontal" }
  mid.style.horizontal_spacing = 8
  mid.style.top_margin = 8
  local lw = math.floor((W - 8) * 0.6)
  view.lw = lw
  if view.mode == "make" then
    view.el.chain = GB.region(mid, "gb_chain", lw, midh)
  else
    view.el.imports = GB.region(mid, "gb_imports", lw, midh, true)
  end
  view.el.transit = GB.region(mid, "gb_transit", W - 8 - lw, midh, true)
  local r3h = rest - midh - 8 - 8
  local r3 = f.add { type = "flow", direction = "horizontal" }
  r3.style.horizontal_spacing = 8
  r3.style.top_margin = 8
  local hw = math.floor((W - 8) / 2)
  view.el.hot = GB.region(r3, "gb_hot", hw, r3h, true)
  local mm = GB.map_frame(r3, surface.index, W - 8 - hw, r3h)
  view.el.map = mm
  view.map_w, view.map_h = W - 8 - hw - 4, r3h - 4
  GB.sp_refresh(player, st, view)
end

-- Platforms carrying spoilables: on a planet, those heading there (or in its orbit); on a
-- platform, that one. Freshness now and on arrival (if it keeps rotting the same way).
function GB.transit(player, surface)
  local out = {}
  local here = surface.planet and surface.planet.name
  for _, pf in pairs(player.force.platforms or {}) do
    pcall(function()
      if not (pf.valid and pf.hub and pf.hub.valid) then return end
      local mine = surface.platform and surface.platform == pf
      local dest
      local sch = pf.schedule
      local rec = sch and sch.records and sch.records[sch.current]
      dest = rec and rec.station
      local conn = pf.space_connection
      local at = pf.space_location and pf.space_location.name
      local coming = here and ((conn and dest == here) or (not conn and at == here))
      if not (mine or coming) then return end
      -- time to arrive (ticks), when it can be worked out
      local eta
      if conn and pf.speed and pf.speed > 0 and conn.length then
        local toward_to = conn.to and conn.to.name == dest
        local left = toward_to and (1 - (pf.distance or 0)) or (pf.distance or 0)
        eta = left * conn.length / pf.speed
        if eta > 216000 then eta = nil end
      end
      local inv = pf.hub.get_inventory(defines.inventory.hub_main)
      if not inv then return end
      local items = {}
      local now = game.tick
      for k = 1, #inv do
        local s = inv[k]
        if s.valid_for_read and GB.life(s.name) > 0 then
          local x = items[s.name]
          if not x then x = { name = s.name, n = 0, fs = 0, lost = 0 }; items[s.name] = x end
          x.n = x.n + s.count
          x.fs = x.fs + (1 - (s.spoil_percent or 0)) * s.count
          if eta and (s.spoil_tick or 0) - now < eta then x.lost = x.lost + s.count end
        end
      end
      local list = {}
      for _, x in pairs(items) do
        x.fresh = x.fs / x.n
        x.arrive = eta and math.max(0, x.fresh - eta / GB.life(x.name)) or nil
        list[#list + 1] = x
      end
      if #list == 0 then return end
      table.sort(list, function(p, q) return p.n > q.n end)
      -- where it came from: the other end of the route (it may be flying toward either end)
      local from = conn and ((conn.to and conn.to.name == dest) and (conn.from and conn.from.name) or (conn.to and conn.to.name))
      out[#out + 1] = { name = pf.name, from = from, to = dest, at = (not conn) and at or nil, eta = eta,
        items = list, mine = mine }
    end)
  end
  return out
end

function GB.sp_put_transit(player, st, view, list)
  GB.put(view, "transit", view.el.transit, function(r)
    GB.caption(r, { "production-plus.sp-transit" }, { view.mode == "platform" and "production-plus.sp-transit-hint-pf" or "production-plus.sp-transit-hint" })
    if #list == 0 then
      local l = r.add { type = "label", caption = { "production-plus.sp-transit-none" } }
      l.style.font_color = CLR.LABEL
      return
    end
    for _, p in ipairs(list) do
      local h = r.add { type = "label", caption = { "", "[img=item/space-platform-foundation] ", p.name, "  ",
        p.at and { "production-plus.sp-tr-orbit", GB.loc_name(p.at) }
          or { "production-plus.sp-tr-route", GB.loc_name(p.from), GB.loc_name(p.to), p.eta and GB.fmt_dur(p.eta) or "?" } } }
      h.style.font = "default-bold"
      h.style.top_margin = 4
      local t = r.add { type = "table", column_count = 3 }
      t.style.horizontal_spacing = 10
      t.style.left_margin = 16
      for k = 1, math.min(5, #p.items) do
        local x = p.items[k]
        t.add { type = "label", caption = { "", "[item=" .. x.name .. "] ", GB.item_name(x.name), " ×", short(x.n) } }.style.width = 230
        local f = t.add { type = "label", caption = x.arrive and { "production-plus.sp-tr-fresh", math.floor(x.fresh * 100 + 0.5), math.floor(x.arrive * 100 + 0.5) }
          or { "production-plus.sp-tr-now", math.floor(x.fresh * 100 + 0.5) } }
        f.style.font_color = GB.fresh_color(x.arrive or x.fresh)
        t.add { type = "label", caption = x.lost > 0 and { "production-plus.sp-tr-lost", short(x.lost) } or "" }.style.font_color = GB.STATE.bad
      end
    end
  end)
end

function GB.loc_name(name)
  if not name then return "?" end
  local p = prototypes.space_location and prototypes.space_location[name]
  return p and p.localised_name or name
end

-- Items in recipe order: depth = longest chain of spoilable ingredients behind an item.
function GB.chain(last)
  local items = last.items
  local fresh = {}
  for name, it in pairs(items) do if it.fn > 0 then fresh[name] = it.fs / it.fn end end
  local edges, has_in = {}, {}
  for rname in pairs(last.rec or {}) do
    local r = prototypes.recipe[rname]
    if r then
      for _, ing in ipairs(r.ingredients) do
        if ing.type == "item" and fresh[ing.name] then
          for _, pr in ipairs(r.products) do
            if pr.type == "item" and fresh[pr.name] and pr.name ~= ing.name then
              edges[ing.name] = edges[ing.name] or {}
              edges[ing.name][pr.name] = true
              has_in[pr.name] = true
            end
          end
        end
      end
    end
  end
  local depth = {}
  for name in pairs(fresh) do depth[name] = 0 end
  for _ = 1, 8 do
    local moved = false
    for a, outs in pairs(edges) do
      for b in pairs(outs) do
        if depth[b] < depth[a] + 1 and depth[a] < 7 then depth[b] = depth[a] + 1; moved = true end
      end
    end
    if not moved then break end
  end
  local levels = {}
  for name, dpt in pairs(depth) do
    levels[dpt + 1] = levels[dpt + 1] or {}
    table.insert(levels[dpt + 1], name)
  end
  local out = {}
  for i = 1, 8 do
    if levels[i] then
      table.sort(levels[i], function(a, b) return (items[a].fn or 0) > (items[b].fn or 0) end)
      out[#out + 1] = levels[i]
    end
  end
  local drop
  for a, outs in pairs(edges) do
    for b in pairs(outs) do
      local dd = fresh[a] - fresh[b]
      if not drop or dd > drop.d then drop = { a = a, b = b, d = dd } end
    end
  end
  return out, fresh, drop, next(edges) ~= nil
end

function GB.fresh_color(f) return f >= 0.8 and GB.STATE.ok or (f >= 0.5 and GB.STATE.warn or GB.STATE.bad) end

function GB.sp_refresh(player, st, view)
  local surface = game.surfaces[view.surface] or player.surface
  local fkey = GB.key(player.force, surface)
  local job = GB.data().jobs[fkey]
  local last = job and job.last
  if GB.sp_mode(player.force, surface) ~= view.mode then
    -- what spoilage means here changed (started making spoilables, say): a new page
    st.gb_view = nil
    build_window(player)
    return
  end
  if view.el.sub and view.el.sub.valid then
    local sub = last and { "production-plus.gb-sp-sub", GB.fmt_dur(game.tick - last.t), last.n, GB.fmt_dur(last.P) }
      or { "production-plus.gb-sp-waiting" }
    -- the last pass ran slowly while nobody looked: a full-rate one is under way
    if last and last.slow then sub = { "production-plus.age-refreshing", sub } end
    view.el.sub.caption = sub
  end
  local items = last and last.items or {}
  local mins = last and math.max(last.P or GB.P0, 60) / 3600 or 1
  local rates = {}
  pcall(function()
    local stats = player.force.get_item_production_statistics(surface)
    local idx = defines.flow_precision_index.ten_minutes
    for name in pairs(items) do
      rates[name] = {
        made = stats.get_flow_count { name = name, category = "output", precision_index = idx, count = true } / 10,
        used = stats.get_flow_count { name = name, category = "input", precision_index = idx, count = true } / 10 }
    end
  end)
  local rot, made, stock = 0, 0, 0
  for name, it in pairs(items) do
    rot, stock = rot + it.rot / mins, stock + it.stock
    made = made + (rates[name] and rates[name].made or 0)
  end
  local transit = GB.transit(player, surface)
  if view.mode ~= "none" then view.hot = GB.hot_groups(last) else view.hot = {} end

  -- banner
  local head, detail, col = nil, "", GB.STATE.ok
  if not last and view.mode ~= "none" then
    head, col = { "production-plus.gb-sp-waiting" }, CLR.LABEL
  elseif view.mode == "make" then
    local where = last.where or {}
    local wk, wv = nil, 0
    for k, v in pairs(where) do if v > wv then wk, wv = k, v end end
    if rot < 0.5 then
      head = { "production-plus.sp-make-ok" }
    else
      local pct = made > 0 and rot / made or nil
      col = (not pct or pct >= 0.05) and GB.STATE.bad or (pct >= 0.01 and GB.STATE.warn or GB.STATE.ok)
      head = pct and { "production-plus.sp-make-head", short(rot), string.format("%.0f", pct * 100) } or { "production-plus.sp-make-head-nopct", short(rot) }
      if wk then
        local ti, tv = nil, 0
        for name, v in pairs((last.wi or {})[wk] or {}) do if v > tv then ti, tv = name, v end end
        detail = { "", { "production-plus.sp-make-where", { "production-plus.sp-in-" .. wk }, ti and ("[item=" .. ti .. "] " ) or "", ti and GB.item_name(ti) or "" } }
        local g = view.hot[1]
        if g then detail[#detail + 1] = { "production-plus.sp-make-spot", GB.ent_name(g.ename), g.count, net_place(player, { cx = g.cx, cy = g.cy, surface = view.surface }) } end
      end
    end
  elseif view.mode == "import" then
    local main, mu = nil, -1
    for name, it in pairs(items) do
      local u = rates[name] and rates[name].used or 0
      if (it.fn > 0 or it.stock > 0) and u > mu then main, mu = name, u end
    end
    if not main then
      head, col = { "production-plus.sp-imp-none" }, CLR.LABEL
    else
      local it = items[main]
      local used = it.fn > 0 and it.fs / it.fn or nil
      local land = (it.ln or 0) > 0 and it.ls / it.ln or nil
      col = used and GB.fresh_color(used) or CLR.LABEL
      if land and used then head = { "production-plus.sp-imp-head", "[item=" .. main .. "]", GB.item_name(main), math.floor(land * 100 + 0.5), math.floor(used * 100 + 0.5) }
      elseif used then head = { "production-plus.sp-imp-head-used", "[item=" .. main .. "]", GB.item_name(main), math.floor(used * 100 + 0.5) }
      else head = { "production-plus.sp-imp-head-stock", "[item=" .. main .. "]", GB.item_name(main), short(it.stock) } end
      local wait = (land and used and land > used) and (land - used) * GB.life(main) or nil
      detail = { "production-plus.sp-imp-detail", wait and GB.fmt_dur(wait) or "—", short(it.rot / mins) }
    end
  elseif view.mode == "platform" then
    head = { "production-plus.sp-pf-head", short(stock), short(rot) }
    col = rot >= 1 and GB.STATE.warn or GB.STATE.ok
    local p = transit[1]
    if p and p.to and not p.at then detail = { "production-plus.sp-pf-detail", GB.loc_name(p.to), p.eta and GB.fmt_dur(p.eta) or "?" } end
  else
    head, col = { "production-plus.sp-none" }, CLR.LABEL
    detail = #transit > 0 and { "production-plus.sp-none-transit" } or { "production-plus.sp-none-d" }
  end
  GB.put(view, "banner", view.el.banner, function(r)
    local h = r.add { type = "label", caption = head }
    h.style.font = "heading-2"
    h.style.font_color = col
    local d = r.add { type = "label", caption = detail }
    d.style.font_color = { 0.85, 0.85, 0.85 }
  end)

  -- where it sits (planets that make spoilables)
  if view.el.tiles and last then
    local total = 0
    for _, v in pairs(last.where or {}) do total = total + v end
    for k, t in pairs(view.el.tiles) do
      if t.value.valid then
        local v = (last.where or {})[k] or 0
        local rate = v / mins
        t.value.caption = { "production-plus.gb-per-min", short(rate) }
        t.value.style.font_color = rate >= 1 and (total > 0 and v / total > 0.5 and GB.STATE.bad or GB.STATE.warn) or CLR.LABEL
        t.bar.value = total > 0 and v / total or 0
        t.bar.style.color = (total > 0 and v / total > 0.5) and GB.STATE.bad or GB.STATE.warn
        local ti, tv = nil, 0
        for name, n in pairs((last.wi or {})[k] or {}) do if n > tv then ti, tv = name, n end end
        t.note.caption = rate >= 1 and { "", { "production-plus.sp-w-" .. k .. "-note" }, ti and ("  [item=" .. ti .. "]") or "" } or { "production-plus.sp-w-fine" }
      end
    end
  end

  -- the chain (planets that make spoilables)
  if view.el.chain then
  -- 1. chain freshness
    GB.put(view, "chain", view.el.chain, function(r)
      GB.caption(r, { "production-plus.gb-chain" }, { "production-plus.gb-chain-hint" })
      local levels, fresh, drop, linked = {}, {}, nil, false
      if last then levels, fresh, drop, linked = GB.chain(last) end
      local row = r.add { type = "flow", direction = "horizontal" }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 6
      row.style.top_margin = 6
      if #levels == 0 then
        local l = row.add { type = "label", caption = { "production-plus.gb-none-fresh" } }
        l.style.font_color = CLR.LABEL
      end
      for i, lvl in ipairs(levels) do
        if i > 1 and linked then
          local a = row.add { type = "label", caption = "›" }
          a.style.font = "heading-1"
          a.style.font_color = CLR.LABEL
        end
        local col = row.add { type = "flow", direction = "vertical" }
        col.style.vertical_spacing = 2
        for k = 1, math.min(2, #lvl) do
          local name = lvl[k]
          local fv = fresh[name] or 0
          local tf = col.add { type = "frame", style = "pp_cell", direction = "horizontal",
            tooltip = { "production-plus.gb-chain-tile", GB.item_name(name), math.floor(fv * 100 + 0.5) } }
          tf.style.padding = { 2, 6 }
          local tile = tf.add { type = "flow", direction = "horizontal" }
          tile.style.vertical_align = "center"
          tile.style.horizontal_spacing = 4
          tile.add { type = "sprite", sprite = "item/" .. name }
          local l = tile.add { type = "label", caption = string.format("%d%%", math.floor(fv * 100 + 0.5)) }
          l.style.font = "default-bold"
          l.style.font_color = GB.fresh_color(fv)
        end
        if #lvl > 2 then
          local more = col.add { type = "label", caption = { "production-plus.gb-more", #lvl - 2 } }
          more.style.font_color = CLR.LABEL
        end
      end
      local foot = r.add { type = "label", caption = (drop and drop.d > 0.02) and
        { "production-plus.gb-chain-drop", "[item=" .. drop.a .. "]", "[item=" .. drop.b .. "]", math.floor(drop.d * 100 + 0.5) }
        or (linked and { "production-plus.gb-chain-even" } or "") }
      foot.style.font_color = CLR.LABEL
      foot.style.top_margin = 4
    end)
  end

  -- imports (planets that only receive spoilables)
  if view.el.imports then
    local rows = {}
    for name, it in pairs(items) do
      if it.fn > 0 or it.stock > 0 then
        rows[#rows + 1] = { name = name, it = it, use = rates[name] and rates[name].used or 0 }
      end
    end
    table.sort(rows, function(p, q) return p.use > q.use end)
    GB.put(view, "imports", view.el.imports, function(r)
      GB.caption(r, { "production-plus.sp-imports" }, { "production-plus.sp-imports-hint" })
      if #rows == 0 then
        local l = r.add { type = "label", caption = { "production-plus.sp-imp-none" } }
        l.style.font_color = CLR.LABEL
      end
      for _, x in ipairs(rows) do
        local it = x.it
        local life = GB.life(x.name)
        local used = it.fn > 0 and it.fs / it.fn or nil
        local land = (it.ln or 0) > 0 and it.ls / it.ln or nil
        local top = r.add { type = "flow", direction = "horizontal" }
        top.style.vertical_align = "center"
        top.style.horizontal_spacing = 8
        top.style.top_margin = 6
        top.add { type = "sprite", sprite = "item/" .. x.name }
        local nl = top.add { type = "label", caption = GB.item_name(x.name) }
        nl.style.font = "default-bold"
        nl.style.width = 240
        local fl = top.add { type = "label", caption = { "production-plus.sp-imp-fresh", land and string.format("%d%%", math.floor(land * 100 + 0.5)) or "—",
          used and string.format("%d%%", math.floor(used * 100 + 0.5)) or "—" }, tooltip = { "production-plus.sp-imp-fresh-tooltip" } }
        fl.style.width = 120
        if used then fl.style.font_color = GB.fresh_color(used) end
        local b = top.add { type = "progressbar", value = used or 0, tooltip = { "production-plus.sp-imp-fresh-tooltip" } }
        b.style.width = math.max(80, view.lw - 16 - 32 - 240 - 120 - 40)
        b.style.color = used and GB.fresh_color(used) or GB.STATE.idle
        local wait = (land and used and land > used) and (land - used) * life or nil
        local smin = x.use > 0 and it.stock / x.use or nil   -- minutes of use in stock
        local over = smin and smin * 3600 > life
        local line = r.add { type = "label", caption = { "", { "production-plus.sp-imp-wait", wait and GB.fmt_dur(wait) or "—" }, "  ·  ",
          smin and { "production-plus.sp-imp-stock", short(it.stock), GB.fmt_dur(smin * 3600), GB.fmt_dur(life) }
            or { "production-plus.sp-imp-stock-unused", short(it.stock), GB.fmt_dur(life) } } }
        line.style.left_margin = 40
        line.style.font_color = over and GB.STATE.warn or { 0.8, 0.8, 0.8 }
        if over then line.tooltip = { "production-plus.sp-imp-over-tooltip" } end
      end
    end)
  end

  -- in transit
  GB.sp_put_transit(player, st, view, transit)

  -- where it rots
  if view.el.hot then
  -- 4. where it rots
    if st.gb_hot and not view.hot[st.gb_hot] then st.gb_hot = nil end
    GB.put(view, "hot", view.el.hot, function(r)
      GB.caption(r, { "production-plus.gb-hot" }, { "production-plus.gb-hot-hint" })
      if #view.hot == 0 then
        local l = r.add { type = "label", caption = { "production-plus.gb-hot-none" } }
        l.style.font_color = CLR.LABEL
      end
      for i, g in ipairs(view.hot) do
        local on = st.gb_hot == i
        local fr = r.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = { pp = "gb_hot", i = i },
          tooltip = { "production-plus.gb-hot-tooltip" } }
        fr.style.horizontally_stretchable = true
        local row = fr.add { type = "flow", direction = "horizontal", tags = { pp = "gb_hot", i = i } }
        row.style.vertical_align = "center"
        row.style.horizontal_spacing = 8
        row.add { type = "sprite", sprite = "item/" .. g.item, tags = { pp = "gb_hot", i = i } }
        local l = row.add { type = "label", tags = { pp = "gb_hot", i = i },
          caption = { "production-plus.gb-hot-place", GB.ent_name(g.ename), g.count, net_place(player, { cx = g.cx, cy = g.cy, surface = view.surface }) } }
        l.style.horizontally_stretchable = true
        if on then l.style.font_color = CLR.SELECTED_TEXT end
        local v = row.add { type = "label", caption = { "production-plus.gb-per-min", short(g.rate) }, tags = { pp = "gb_hot", i = i } }
        v.style.width = 90
        v.style.horizontal_align = "right"
        v.style.font_color = on and CLR.SELECTED_TEXT or (g.rate > 50 and GB.STATE.bad or GB.STATE.warn)
        row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/center", "utility/search_icon"),
          tags = { pp = "gb_go", x = g.cx, y = g.cy }, tooltip = { "production-plus.gb-go-tooltip" } }
      end
    end)
    GB.sp_map(player, st, view)
  end
end

-- Places that rot together: same item, close together.
function GB.hot_groups(last)
  if not last then return {} end
  local per_item = {}
  for un, h in pairs(last.hot or {}) do
    for item, n in pairs(h.items) do
      per_item[item] = per_item[item] or {}
      table.insert(per_item[item], { un = un, x = h.x, y = h.y, hw = 0.5, hh = 0.5, sig = item, n = n, ename = h.ename })
    end
  end
  local out = {}
  local mins = math.max(last.P or GB.P0, 60) / 3600
  for item, pts in pairs(per_item) do
    for _, g in ipairs(LG.near_groups(pts, 16, 3)) do
      local n, x1, y1, x2, y2, cnt = 0, math.huge, math.huge, -math.huge, -math.huge, {}
      for _, p in ipairs(g.members) do
        n = n + p.n
        x1, y1, x2, y2 = math.min(x1, p.x), math.min(y1, p.y), math.max(x2, p.x), math.max(y2, p.y)
        cnt[p.ename] = (cnt[p.ename] or 0) + 1
      end
      local ename, best = nil, 0
      for k, v in pairs(cnt) do if v > best then ename, best = k, v end end
      out[#out + 1] = { item = item, n = n, rate = n / mins, ename = ename, count = #g.members,
        box = { x1 - 1, y1 - 1, x2 + 1, y2 + 1 }, cx = (x1 + x2) / 2, cy = (y1 + y2) / 2 }
    end
  end
  table.sort(out, function(a, b) return a.rate > b.rate end)
  for i = #out, 13, -1 do out[i] = nil end
  return out
end

function GB.sp_map(player, st, view)
  local mm = view.el.map
  if not (mm and mm.valid) then return end
  GB.clear_marks(st)
  local surface = game.surfaces[view.surface]
  local sel = st.gb_hot and view.hot[st.gb_hot]
  local box
  for i, g in ipairs(view.hot) do
    local on = sel == g
    GB.mark(st, rendering.draw_circle, { color = on and { 1, 0.85, 0, 0.9 } or { 1, 0.4, 0.35, 0.6 }, radius = math.max(1.5, math.min(12, math.sqrt(g.rate))),
      filled = not on, width = 4, target = { g.cx, g.cy }, surface = surface, players = { player }, render_mode = "chart" })
    if on then
      GB.mark(st, rendering.draw_rectangle, { color = { 1, 0.85, 0 }, width = 4, filled = false,
        left_top = { g.box[1], g.box[2] }, right_bottom = { g.box[3], g.box[4] }, surface = surface, players = { player }, render_mode = "chart" })
    end
    if not box then box = { g.box[1], g.box[2], g.box[3], g.box[4] }
    elseif not sel then box = { math.min(box[1], g.box[1]), math.min(box[2], g.box[2]), math.max(box[3], g.box[3]), math.max(box[4], g.box[4]) } end
    if i >= 12 then break end
  end
  if sel then box = { sel.box[1] - 16, sel.box[2] - 16, sel.box[3] + 16, sel.box[4] + 16 } end
  if box and view.map_box ~= table.concat(box, ",") then
    view.map_box = table.concat(box, ",")
    GB.fit(mm, box, player, view.map_w, view.map_h)
  end
end

---------------------------------------------------------------------------
-- Agriculture (0.4.0): one page. Tiles on top, the map and harvest timeline, then the
-- farms (towers whose fields touch) beside the nutrient loop with its live gauge.
---------------------------------------------------------------------------

function GB.tower_cap(proto)
  local ok, r = pcall(function() return proto.growth_area_radius end)
  r = ok and r or 4
  local n = 2 * math.floor(r) + 1
  return math.max(1, n * n - 1)
end

-- Width of a tower's field in tiles (plots are 3 x 3 tiles).
function GB.field_w(proto)
  local ok, r = pcall(function() return proto.growth_area_radius end)
  r = ok and r or 4
  return (2 * math.floor(r) + 1) * 3
end

-- Readable text for an entity status ("full_output" -> "Full output").
function GB.status_key(status)
  if not GB.st_names then
    GB.st_names = {}
    for k, v in pairs(defines.entity_status) do GB.st_names[v] = k end
  end
  return GB.st_names[status] or "?"
end

function GB.status_text(status)
  local s = GB.status_key(status):gsub("_", " ")
  return s:sub(1, 1):upper() .. s:sub(2)
end

-- A tower waiting for its plants to grow is doing its job, not idle.
function GB.tower_ok(status)
  if status == defines.entity_status.working then return true end
  local k = GB.status_key(status)
  return k:find("grow", 1, true) ~= nil or k:find("plant", 1, true) ~= nil and k:find("no_", 1, true) == nil
end

function GB.state_color(status)
  local es = defines.entity_status
  if GB.tower_ok(status) then return GB.STATE.ok end
  if status == es.no_power or status == es.full_output or status == es.low_power then return GB.STATE.bad end
  return GB.STATE.warn
end

function GB.plant_product(plant)
  local ok, n = pcall(function()
    local pr = plant.prototype.mineable_properties.products
    return pr and pr[1] and pr[1].name
  end)
  return ok and n or nil
end

function GB.growth_ticks(plant)
  GB.gt = GB.gt or {}
  local v = GB.gt[plant.name]
  if v == nil then
    v = false
    pcall(function() v = plant.prototype.growth_ticks or false end)
    GB.gt[plant.name] = v
  end
  return v
end

function GB.farms(player, surface)
  local towers = surface.find_entities_filtered { type = "agricultural-tower", force = player.force }
  local now = game.tick
  local idle_seen = GB.data().idle
  local pts, all = {}, { towers = #towers, growing = 0, ready = 0, problems = 0, bins = {} }
  for k = 1, 10 do all.bins[k] = {} end
  local fw
  for _, t in ipairs(towers) do
    local un = t.unit_number
    local p = t.position
    fw = fw or GB.field_w(t.prototype)
    local plants = {}
    pcall(function() plants = t.owned_plants or {} end)
    local prod_cnt, ready, prog = {}, 0, 0
    for _, pl in ipairs(plants) do
      if pl.valid then
        local tg = pl.tick_grown or now
        local pn = GB.plant_product(pl) or pl.name
        prod_cnt[pn] = (prod_cnt[pn] or 0) + 1
        if tg <= now then
          ready, prog = ready + 1, prog + 1
        else
          local gt = GB.growth_ticks(pl)
          if gt and gt > 0 then prog = prog + math.max(0, math.min(1, 1 - (tg - now) / gt)) end
          local b = math.floor((tg - now) / 1800) + 1
          if b <= 10 then all.bins[b][pn] = (all.bins[b][pn] or 0) + 1 end
        end
      end
    end
    local product, best = nil, 0
    for k, v in pairs(prod_cnt) do if v > best then product, best = k, v end end
    local status = t.status
    local ok = GB.tower_ok(status)
    if ok then idle_seen[un] = nil else idle_seen[un] = idle_seen[un] or now end
    all.growing = all.growing + #plants - ready
    all.ready = all.ready + ready
    if not ok then all.problems = all.problems + 1 end
    local f = GB.field_w(t.prototype)
    pts[#pts + 1] = { un = un, x = p.x, y = p.y, hw = f / 2, hh = f / 2, sig = "t", product = product, plants = #plants,
      ready = ready, prog = prog, cap = GB.tower_cap(t.prototype), status = status, ok = ok, rate = GB.tower_rate(un),
      since = idle_seen[un] }
  end
  local farms = {}
  -- fields that touch (or nearly: 1 tile apart) make one farm
  for _, g in ipairs(LG.near_groups(pts, (fw or 27) + 2, 1)) do
    local f = { towers = g.members, plants = 0, cap = 0, rate = 0, ready = 0, prog = 0, ok = 0, bad = 0, longest = 0, pc = {} }
    local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
    for _, tw in ipairs(g.members) do
      f.plants, f.cap, f.rate, f.ready, f.prog = f.plants + tw.plants, f.cap + tw.cap, f.rate + tw.rate, f.ready + tw.ready, f.prog + tw.prog
      x1, y1 = math.min(x1, tw.x - tw.hw), math.min(y1, tw.y - tw.hh)
      x2, y2 = math.max(x2, tw.x + tw.hw), math.max(y2, tw.y + tw.hh)
      if tw.product then f.pc[tw.product] = (f.pc[tw.product] or 0) + 1 end
      if tw.ok then f.ok = f.ok + 1 else
        f.bad = f.bad + 1
        f.longest = math.max(f.longest, now - (tw.since or now))
      end
      tw.farm = #farms + 1
    end
    local best = 0
    for k, v in pairs(f.pc) do if v > best then f.product, best = k, v end end
    f.box = { x1, y1, x2, y2 }
    f.cx, f.cy = (x1 + x2) / 2, (y1 + y2) / 2
    farms[#farms + 1] = f
  end
  table.sort(farms, function(a, b)
    if (a.bad > 0) ~= (b.bad > 0) then return a.bad > 0 end
    return #a.towers > #b.towers
  end)
  for i, f in ipairs(farms) do for _, tw in ipairs(f.towers) do tw.farm = i end end
  return farms, all
end

-- Nutrients: made, used, burned, and what's loaded in the machines that burn them.
GB.NUT = "nutrients"
GB.LOW = 30   -- seconds of fuel left that counts as running low

function GB.recipe_rate(e, r, name, side, typ)
  local per = 0
  for _, x in ipairs(side == "out" and r.products or r.ingredients) do
    if x.type == (typ or "item") and x.name == name then
      local a = x.amount or ((x.amount_min or 0) + (x.amount_max or 0)) / 2
      per = per + a * (x.probability or 1)
    end
  end
  if per <= 0 then return 0 end
  local speed, prod = 1, 0
  pcall(function() speed = e.crafting_speed or 1 end)
  if side == "out" then pcall(function() prod = e.productivity_bonus or 0 end) end
  return per * (1 + prod) * speed * 60 / math.max(r.energy, 1 / 60)
end

-- Does this machine burn nutrients? fuel_categories can be a set or a list, depending on version.
function GB.burns_nut(e, cat)
  local yes = false
  local function has(t)
    if type(t) ~= "table" then return false end
    if t[cat] then return true end
    for k, v in pairs(t) do if v == cat or k == cat then return true end end
    return false
  end
  pcall(function()
    local b = e.burner
    if not b then return end
    yes = has(b.fuel_categories)
    if not yes then
      local bp = e.prototype.burner_prototype
      yes = bp and has(bp.fuel_categories) or false
    end
  end)
  return yes
end

function GB.nut_qualities(stats)
  local qs = {}
  for q in pairs(prototypes.quality) do
    local ok, n = pcall(function()
      return stats.get_input_count({ name = GB.NUT, quality = q }) + stats.get_output_count({ name = GB.NUT, quality = q })
    end)
    if ok and n and n > 0 then qs[#qs + 1] = q end
  end
  if #qs == 0 then qs[1] = "normal" end
  return qs
end

-- Made and used per minute over the last ~10 s (one_minute samples are 12 ticks).
function GB.nut_now(stats, qs)
  local idx = defines.flow_precision_index.one_minute
  local m, u = 0, 0
  for _, q in ipairs(qs) do
    for i = 1, 50 do
      local id = { name = GB.NUT, quality = q }
      m = m + stats.get_flow_count { name = id, category = "input", precision_index = idx, sample_index = i, count = true }
      u = u + stats.get_flow_count { name = id, category = "output", precision_index = idx, sample_index = i, count = true }
    end
  end
  return m * 6, u * 6
end

function GB.nutrients(player, surface)
  local out = { made = 0, used = 0, from = {}, to = {}, fuel = 0, starving = 0, rot = 0, burners = 0, low = 0, energy = 0, draw = 0 }
  local nut = prototypes.item[GB.NUT]
  if not nut then out.none = true return out end
  local cat = "nutrients"
  pcall(function() cat = nut.fuel_category or cat end)
  local stats = player.force.get_item_production_statistics(surface)
  local idx = defines.flow_precision_index.ten_minutes
  out.qs = GB.nut_qualities(stats)
  for _, q in ipairs(out.qs) do
    local id = { name = GB.NUT, quality = q }
    out.made = out.made + stats.get_flow_count { name = id, category = "input", precision_index = idx, count = true } / 10
    out.used = out.used + stats.get_flow_count { name = id, category = "output", precision_index = idx, count = true } / 10
  end
  out.stats = stats
  -- rotting isn't in the statistics; the scan's estimate can't be more than what's left over
  local rec = GB.rec(GB.key(player.force, surface), "spoilage")
  out.rot = math.min(GB.vs_read(rec, GB.NUT, idx) / 10, math.max(0, out.made - out.used))
  local fuel_value = nut.fuel_value or 0
  local ms = surface.find_entities_filtered { type = { "assembling-machine", "furnace" }, force = player.force }
  local es = defines.entity_status
  for _, e in ipairs(ms) do
    local status = e.status
    local working = status == es.working
    local ok, r = pcall(function() return e.get_recipe() end)
    r = ok and r or nil
    if r then
      local made = GB.recipe_rate(e, r, GB.NUT, "out")
      if made > 0 then
        local x = out.from[r.name] or { n = 0, w = 0, rate = 0 }
        out.from[r.name] = x
        x.n = x.n + 1
        if working then x.w, x.rate = x.w + 1, x.rate + made end
      end
      local used = GB.recipe_rate(e, r, GB.NUT, "in")
      if used > 0 then
        local x = out.to[r.name] or { n = 0, w = 0, rate = 0 }
        out.to[r.name] = x
        x.n = x.n + 1
        if working then x.w, x.rate = x.w + 1, x.rate + used end
      end
    end
    if GB.burns_nut(e, cat) then
      out.burners = out.burners + 1
      if status == es.no_fuel then out.starving = out.starving + 1 end
      local w = 0
      pcall(function() w = e.prototype.get_max_energy_usage(e.quality) end)
      -- fuel loaded: what's burning plus what's in the fuel slots (J)
      local j = 0
      pcall(function()
        local b = e.burner
        j = b.remaining_burning_fuel or 0
        local inv = b.inventory
        if inv then
          for k = 1, #inv do
            local s = inv[k]
            if s.valid_for_read then j = j + s.count * (s.prototype.fuel_value or 0) end
          end
        end
      end)
      if w > 0 then
        out.energy, out.draw = out.energy + j, out.draw + w
        if status ~= es.no_fuel and j / (w * 60) < GB.LOW then out.low = out.low + 1 end
        if working and fuel_value > 0 then out.fuel = out.fuel + w * 3600 / fuel_value end
      end
    end
  end
  out.reserve = out.draw > 0 and out.energy / (out.draw * 60) or nil   -- seconds every burner could keep going
  return out
end

-- Gauge position 0..1 for a margin (spare / used): balanced in the middle, -50% at the left
-- end, +200% at the right end (log scale above 0). Matches graphics/stall-gauge.png.
function GB.gauge_pos(m)
  if m < 0 then return 0.5 * (1 - math.min(1, -m / 0.5)) end
  return 0.5 + 0.5 * math.min(1, math.log(1 + m) / math.log(3))
end

function GB.gauge_frame(m) return math.floor(GB.gauge_pos(m) * 50 + 0.5) end

function GB.margin(made, used)
  if used > 0 then return (made - used) / used end
  return made > 0 and 2 or 0
end

function GB.pct(m) return string.format("%+d%%", math.floor(m * 100 + 0.5)) end

---------------------------------------------------------------------------
-- Agriculture: layout
---------------------------------------------------------------------------

function GB.ag_layout(f, player, st, view, W, H)
  view.ag = true
  local TW = math.floor((W - 5 * 8) / 6)
  view.tile_w = TW
  view.el.tiles = f.add { type = "flow", direction = "horizontal", name = "gb_tiles" }
  view.el.tiles.style.horizontal_spacing = 8
  local hw = math.floor((W - 8) / 2)
  view.half = hw
  local top = math.floor((H - 76) * 0.4)
  local r2 = f.add { type = "flow", direction = "horizontal" }
  r2.style.horizontal_spacing = 8
  r2.style.top_margin = 8
  local mc = r2.add { type = "flow", direction = "vertical" }
  mc.style.vertical_spacing = 2
  -- Live (a camera on the world, the default) or Map (the chart, with tower dots and farm boxes)
  local live = true
  local hr = mc.add { type = "flow", direction = "horizontal" }
  hr.style.vertical_align = "center"
  hr.style.horizontal_spacing = 4
  hr.style.width = hw
  local lg = hr.add { type = "label", caption = { live and "production-plus.ag-legend-live" or "production-plus.ag-legend" },
    tooltip = { live and "production-plus.ag-legend-live-tooltip" or "production-plus.ag-legend-tooltip" } }
  lg.style.font_color = CLR.LABEL
  local push = hr.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  local mm
  if live then
    local mf = mc.add { type = "frame", style = "inside_shallow_frame" }
    mf.style.width, mf.style.height, mf.style.padding = hw, top - 22, 0
    mm = mf.add { type = "camera", position = { 0, 0 }, surface_index = game.surfaces[view.surface].index, zoom = 0.25 }
    mm.style.width, mm.style.height = hw - 4, top - 26
    view.map_live = true
  else
    mm = GB.map_frame(mc, game.surfaces[view.surface].index, hw, top - 22)
  end
  view.el.map = mm
  view.map_w, view.map_h = hw - 4, top - 26
  view.el.time = GB.region(r2, "gb_time", W - 8 - hw, top)
  local r3 = f.add { type = "flow", direction = "horizontal" }
  r3.style.horizontal_spacing = 8
  r3.style.top_margin = 8
  local rh = H - 76 - top - 16
  view.el.farms = GB.region(r3, "gb_farms", hw, rh, true)
  -- nutrients: gauge and reserve on top, made from / used by under them
  local nw = W - 8 - hw
  local nf = r3.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
  nf.style.width = nw
  nf.style.height = rh
  nf.style.padding = 8
  GB.caption(nf, { "production-plus.ag-nut" }, { "production-plus.ag-nut-hint" })
  local gr = nf.add { type = "flow", direction = "horizontal" }
  gr.style.horizontal_spacing = 16
  gr.style.vertical_align = "center"
  gr.style.top_margin = 4
  local gc = gr.add { type = "flow", direction = "vertical" }
  gc.style.horizontal_align = "center"
  gc.style.vertical_spacing = 0
  local g = gc.add { type = "sprite", sprite = "pp-gauge-25", tooltip = { "production-plus.ag-gauge-tooltip" } }
  g.style.width = 200
  g.style.height = 108
  g.style.stretch_image_to_widget_size = true
  view.el.gauge = g
  local vl = gc.add { type = "flow", direction = "horizontal" }
  vl.style.vertical_align = "bottom"
  vl.style.horizontal_spacing = 6
  view.el.gval = vl.add { type = "label", caption = "…", tooltip = { "production-plus.ag-gauge-tooltip" } }
  view.el.gval.style.font = "heading-1"
  view.el.gacc = vl.add { type = "label", caption = "", tooltip = { "production-plus.ag-acc-tooltip" } }
  view.el.gacc.style.font_color = CLR.LABEL
  view.el.nside = gr.add { type = "flow", direction = "vertical", name = "gb_nside" }
  view.el.nside.style.vertical_spacing = 8
  local lr = nf.add { type = "flow", direction = "horizontal" }
  lr.style.horizontal_spacing = 8
  lr.style.top_margin = 8
  local lw = math.floor((nw - 16 - 8) / 2)
  view.list_w = lw
  local lh = rh - 16 - 28 - 140 - 8
  view.el.from = GB.region(lr, "gb_from", lw, lh, true)
  view.el.to = GB.region(lr, "gb_to", nw - 16 - 8 - lw, lh, true)
  view.gz = { ring = {}, disp = 0.5, phase = 0 }
  GB.ag_refresh(player, st, view)
end

-- A farm's identity: its lowest tower unit number (stays put when the list re-sorts).
function GB.farm_key(fm)
  local k
  for _, t in ipairs(fm.towers or {}) do if t.un and (not k or t.un < k) then k = t.un end end
  return k
end
function GB.farm_by_key(farms, key)
  for _, fm in ipairs(farms) do if GB.farm_key(fm) == key then return fm end end
end

function GB.ag_refresh(player, st, view)
  local surface = game.surfaces[view.surface]
  if not surface then return end
  local farms, all = GB.farms(player, surface)
  view.farms = farms
  -- the picked farm is kept by its towers (the list re-sorts as farms get stuck or recover)
  if st.gb_farm and not GB.farm_by_key(farms, st.gb_farm) then st.gb_farm = nil end
  local nu = GB.nutrients(player, surface)
  -- harvest compared with demand (last 10 minutes)
  local fkey = GB.key(player.force, surface)
  local rec = GB.rec(fkey, "agriculture")
  local stats = GB.stats(player.force, surface, "agriculture")
  local idx = defines.flow_precision_index.ten_minutes
  local got, used = 0, 0
  for name in pairs(rec.tot) do
    got = got + GB.vs_read(rec, name, idx)
    used = used + stats.get_flow_count { name = name, category = "output", precision_index = idx, count = true }
  end
  if view.el.sub and view.el.sub.valid then view.el.sub.caption = { "production-plus.ag-sub", #farms, all.towers } end
  local margin = GB.margin(nu.made, nu.used)
  local mcol = margin >= 0.1 and GB.STATE.ok or (margin >= 0 and GB.STATE.warn or GB.STATE.bad)
  GB.TILE_W = view.tile_w
  GB.put(view, "tiles", view.el.tiles, function(r)
    GB.tile(r, { "production-plus.gb-t-towers" }, tostring(all.towers), nil, { "production-plus.gb-t-towers-tooltip" })
    GB.tile(r, { "production-plus.gb-t-growing" }, { "", short(all.growing), " · ", short(all.ready) },
      all.ready > all.growing * 0.2 and GB.STATE.warn or nil, { "production-plus.gb-t-growing-tooltip" })
    GB.tile(r, { "production-plus.ag-t-problems" }, tostring(all.problems), all.problems > 0 and GB.STATE.bad or GB.STATE.ok,
      { "production-plus.ag-t-problems-tooltip" })
    local pct = used > 0 and math.floor(got / used * 100 + 0.5) or nil
    GB.tile(r, { "production-plus.gb-t-demand" }, pct and (pct .. "%") or "—",
      pct and (pct >= 100 and GB.STATE.ok or (pct >= 90 and GB.STATE.warn or GB.STATE.bad)) or nil,
      { "production-plus.ag-t-demand-tooltip", short(got / 10), short(used / 10) })
    GB.tile(r, { "production-plus.ag-t-spare" }, nu.none and "—" or GB.pct(margin), not nu.none and mcol or nil,
      { "production-plus.ag-t-spare-tooltip", short(nu.made), short(nu.used) })
    GB.tile(r, { "production-plus.gb-t-starving" }, tostring(nu.starving), nu.starving > 0 and GB.STATE.bad or GB.STATE.ok,
      { "production-plus.ag-t-starving-tooltip", nu.burners })
  end)
  -- harvest timeline: plants ripening per 30 s over the next 5 minutes
  GB.put(view, "time", view.el.time, function(r)
    GB.caption(r, { "production-plus.gb-time" }, { "production-plus.gb-time-hint" })
    local max, tot = 1, {}
    for k = 1, 10 do
      local s = 0
      for _, v in pairs(all.bins[k]) do s = s + v end
      tot[k] = s
      if s > max then max = s end
    end
    local t = r.add { type = "table", column_count = 3 }
    t.style.horizontal_spacing = 10
    t.style.vertical_spacing = 2
    t.style.top_margin = 6
    local bw = math.max(100, view.half - 16 - 120 - 160 - 20 - 16)
    for k = 1, 10 do
      local tip = { "production-plus.ag-time-tooltip", tot[k], GB.fmt_dur((k - 1) * 1800), GB.fmt_dur(k * 1800) }
      local l = t.add { type = "label", caption = { "production-plus.gb-time-bin", GB.fmt_dur((k - 1) * 1800), GB.fmt_dur(k * 1800) }, tooltip = tip }
      l.style.width = 120
      l.style.font_color = CLR.LABEL
      local b = t.add { type = "progressbar", value = tot[k] / max, tooltip = tip }
      b.style.width = bw
      b.style.color = { 0.85, 0.7, 0.3 }
      local s = tostring(tot[k])
      for pn, v in pairs(all.bins[k]) do s = s .. "  [item=" .. pn .. "]" .. v end
      local nl = t.add { type = "label", caption = (tot[k] > 0) and s or "", tooltip = tip }
      nl.style.width = 160
    end
  end)
  -- farms
  GB.put(view, "farms", view.el.farms, function(r)
    GB.caption(r, { "production-plus.gb-farms" }, { "production-plus.ag-farms-hint" })
    if #farms == 0 then
      local l = r.add { type = "label", caption = { "production-plus.gb-farms-none" } }
      l.style.font_color = CLR.LABEL
    end
    local mw = math.max(50, math.floor((view.half - 16 - 16 - 28 - 210 - 70 - 140 - 28 - 7 * 8) / 2))
    for i, fm in ipairs(farms) do
      local fk = GB.farm_key(fm)
      local on = st.gb_farm ~= nil and st.gb_farm == fk
      local tg = { pp = "gb_farm", k = fk }
      local tip = { "", { "production-plus.ag-farm-tip", #fm.towers, fm.plants, fm.cap, short(fm.rate) } }
      for k = 1, math.min(8, #fm.towers) do
        local tw = fm.towers[k]
        tip[#tip + 1] = { "production-plus.ag-tower-line", tw.product and ("[item=" .. tw.product .. "]") or "",
          GB.status_text(tw.status), tw.plants, tw.cap, (not tw.ok) and { "production-plus.ag-for", GB.fmt_dur(game.tick - (tw.since or game.tick)) } or "" }
      end
      if #fm.towers > 8 then tip[#tip + 1] = { "production-plus.gb-more", #fm.towers - 8 } end
      local fr = r.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tg, tooltip = tip }
      fr.style.horizontally_stretchable = true
      local row = fr.add { type = "flow", direction = "horizontal", tags = tg, tooltip = tip }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.add { type = "sprite", sprite = fm.product and ("item/" .. fm.product) or "utility/questionmark", tags = tg, tooltip = tip }
      local nm = row.add { type = "label", tags = tg, tooltip = tip,
        caption = { "production-plus.gb-farm-name", #fm.towers, net_place(player, { cx = fm.cx, cy = fm.cy, surface = view.surface }) } }
      nm.style.width = 210
      if on then nm.style.font_color = CLR.SELECTED_TEXT end
      -- soil: plots planted
      local use = fm.cap > 0 and fm.plants / fm.cap or 0
      local b = GB.bar(row, use, mw, false)
      b.tooltip = { "production-plus.ag-soil-tooltip", fm.plants, fm.cap }
      -- growth: average progress of every plant; yellow when ripe plants wait for the towers
      local gp = fm.plants > 0 and fm.prog / fm.plants or 0
      local g = row.add { type = "progressbar", value = gp, tooltip = { "production-plus.ag-growth-tooltip", math.floor(gp * 100 + 0.5), fm.ready } }
      g.style.width = mw
      g.style.color = (fm.ready > math.max(2, fm.plants * 0.1)) and GB.STATE.warn or { 0.45, 0.75, 0.9 }
      local y = row.add { type = "label", caption = { "production-plus.gb-per-min", short(fm.rate) }, tags = tg, tooltip = { "production-plus.ag-rate-tooltip" } }
      y.style.width = 70
      y.style.horizontal_align = "right"
      local s = row.add { type = "label", tags = tg, tooltip = tip,
        caption = fm.bad > 0 and { "production-plus.ag-farm-bad", fm.bad, GB.fmt_dur(fm.longest) } or { "production-plus.ag-farm-ok", fm.ok } }
      s.style.width = 140
      s.style.font_color = on and CLR.SELECTED_TEXT or (fm.bad > 0 and GB.STATE.bad or GB.STATE.ok)
      row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/center", "utility/search_icon"),
        tags = { pp = "gb_go", x = fm.cx, y = fm.cy }, tooltip = { "production-plus.gb-go-tooltip" } }.style.size = 24
    end
  end)
  -- nutrients: side tiles and lists
  GB.TILE_W = 150
  GB.put(view, "nside", view.el.nside, function(r)
    if nu.none then
      local l = r.add { type = "label", caption = { "production-plus.gb-nu-none" } }
      l.style.font_color = CLR.LABEL
      return
    end
    local res = nu.reserve
    GB.tile(r, { "production-plus.ag-reserve" }, res and GB.fmt_dur(res * 60) or "—",
      res and (res >= 120 and GB.STATE.ok or (res >= GB.LOW and GB.STATE.warn or GB.STATE.bad)) or nil,
      { "production-plus.ag-reserve-tooltip", nu.burners })
    GB.tile(r, { "production-plus.ag-low" }, tostring(nu.low), nu.low > 0 and GB.STATE.warn or GB.STATE.ok,
      { "production-plus.ag-low-tooltip", GB.LOW })
    local note = r.add { type = "label", caption = margin < 0 and { "production-plus.gb-gauge-falling" }
      or (margin < 0.1 and { "production-plus.gb-gauge-thin" } or { "production-plus.gb-gauge-fine" }) }
    note.style.font_color = mcol
    note.style.single_line = false
    note.style.maximal_width = math.max(120, view.list_w * 2 - 200 - 16 - 16)
  end)
  local function list(r, rows, title, tip)
    GB.caption(r, title)
    local max = 1e-9
    for _, x in ipairs(rows) do if x.rate > max then max = x.rate end end
    if #rows == 0 then
      local l = r.add { type = "label", caption = { "production-plus.gb-nu-empty" } }
      l.style.font_color = CLR.LABEL
    end
    local t = r.add { type = "table", column_count = 3 }
    t.style.horizontal_spacing = 8
    t.style.vertical_spacing = 6
    t.style.top_margin = 6
    for _, x in ipairs(rows) do
      local nf = t.add { type = "flow", direction = "horizontal", tooltip = x.tip or tip }
      nf.style.vertical_align = "center"
      nf.style.width = math.max(80, view.list_w - 16 - 70 - 60 - 16 - 16)
      if x.sprite then nf.add { type = "sprite", sprite = x.sprite, tooltip = x.tip or tip } end
      nf.add { type = "label", caption = x.caption, tooltip = x.tip or tip }
      local n = t.add { type = "label", caption = { "production-plus.gb-per-min", short(x.rate) }, tooltip = x.tip or tip }
      n.style.width = 70
      n.style.horizontal_align = "right"
      local b = t.add { type = "progressbar", value = x.rate / max, tooltip = x.tip or tip }
      b.style.width = 60
      b.style.color = x.color or { 0.45, 0.85, 0.35 }
    end
  end
  local from, to = {}, {}
  for name, x in pairs(nu.from) do
    local rp = prototypes.recipe[name]
    from[#from + 1] = { caption = rp and rp.localised_name or name, sprite = "recipe/" .. name, rate = x.rate,
      tip = { "production-plus.ag-recipe-tip", x.w, x.n } }
  end
  table.sort(from, function(a, b) return a.rate > b.rate end)
  for name, x in pairs(nu.to) do
    local rp = prototypes.recipe[name]
    to[#to + 1] = { caption = rp and rp.localised_name or name, sprite = "recipe/" .. name, rate = x.rate,
      tip = { "production-plus.ag-recipe-tip", x.w, x.n }, color = { 0.9, 0.6, 0.15 } }
  end
  if nu.burners > 0 then
    to[#to + 1] = { caption = { "production-plus.gb-nu-fuel" }, sprite = "item/" .. GB.NUT, rate = nu.fuel,
      tip = { "production-plus.ag-fuel-tip", nu.burners }, color = { 0.9, 0.6, 0.15 } }
  end
  if nu.rot > 0.05 then
    to[#to + 1] = { caption = { "production-plus.gb-nu-rotted" }, sprite = pick_sprite("item/spoilage", "utility/questionmark"), rate = nu.rot,
      tip = { "production-plus.ag-rot-tip" }, color = GB.STATE.bad }
  end
  table.sort(to, function(a, b) return a.rate > b.rate end)
  GB.put(view, "from", view.el.from, function(r) list(r, from, { "production-plus.gb-nu-from" }, { "production-plus.gb-nu-est" }) end)
  GB.put(view, "to", view.el.to, function(r) list(r, to, { "production-plus.gb-nu-to" }, { "production-plus.gb-nu-est" }) end)
  -- gauge: a reading of the last ~10 s into the last minute's ring
  if not nu.none and nu.stats then
    local ok, m10, u10 = pcall(GB.nut_now, nu.stats, nu.qs)
    local gz = view.gz
    if ok and gz then
      local mm = (m10 > 0 or u10 > 0) and GB.margin(m10, u10) or margin
      gz.ring[#gz.ring + 1] = mm
      if #gz.ring > 30 then table.remove(gz.ring, 1) end
      gz.now = mm
      gz.ten = margin
    end
  end
  GB.fa_map(player, st, view, farms)
end

-- Every few ticks while the page is open: ease the needle towards the last reading and let it
-- swing across the last minute's spread (wide swing = jumpy supply, the reading is rough).
function GB.gauge_tick(player, st)
  local view = st.gb_view
  local gz = view and view.gz
  local g = view and view.el.gauge
  if not (gz and g and g.valid and gz.now) then return end
  local lo, hi = gz.now, gz.now
  for _, m in ipairs(gz.ring) do lo, hi = math.min(lo, m), math.max(hi, m) end
  local plo, phi, pc = GB.gauge_pos(lo), GB.gauge_pos(hi), GB.gauge_pos(gz.now)
  gz.phase = (gz.phase + 0.35) % (2 * math.pi)
  local swing = (phi - plo) / 2
  local target = math.max(plo, math.min(phi, pc + swing * math.sin(gz.phase) * 0.8))
  gz.disp = gz.disp + (target - gz.disp) * 0.3
  local fr = math.floor(gz.disp * 50 + 0.5)
  if gz.fr ~= fr then gz.fr = fr; g.sprite = "pp-gauge-" .. fr end
  local cap = GB.pct(gz.now) .. ((gz.now >= 2) and " ▶" or "")
  local col = gz.now >= 0.1 and GB.STATE.ok or (gz.now >= 0 and GB.STATE.warn or GB.STATE.bad)
  if gz.cap ~= cap then
    gz.cap = cap
    view.el.gval.caption = cap
    view.el.gval.style.font_color = col
  end
  local acc = string.format("±%d%%", math.floor((hi - lo) / 2 * 100 + 0.5))
  if gz.acc ~= acc then gz.acc = acc; view.el.gacc.caption = acc end
end

function GB.fa_map(player, st, view, farms)
  local mm = view.el.map
  if not (mm and mm.valid) then return end
  GB.clear_marks(st)
  local surface = game.surfaces[view.surface]
  local sel = st.gb_farm and GB.farm_by_key(farms, st.gb_farm)
  if view.map_live then
    -- live camera: framed on the picked farm (or all of them); only the picked farm is
    -- outlined, thinly (anything drawn here also shows in the world)
    local box
    for _, fm in ipairs(farms) do
      if not box then box = { fm.box[1], fm.box[2], fm.box[3], fm.box[4] }
      else box = { math.min(box[1], fm.box[1]), math.min(box[2], fm.box[2]), math.max(box[3], fm.box[3]), math.max(box[4], fm.box[4]) } end
    end
    if sel then
      box = sel.box
      GB.mark(st, rendering.draw_rectangle, { color = { 1, 0.85, 0, 0.8 }, width = 2, filled = false,
        left_top = { sel.box[1], sel.box[2] }, right_bottom = { sel.box[3], sel.box[4] }, surface = surface, players = { player } })
    end
    if box and view.map_box ~= table.concat(box, ",") then
      view.map_box = table.concat(box, ",")
      GB.fit_cam(mm, box, view.map_w, view.map_h)
    end
    return
  end
  local box
  for _, fm in ipairs(farms) do
    GB.mark(st, rendering.draw_rectangle, { color = fm.bad > 0 and { 0.6, 0.2, 0.15, 0.5 } or { 0.2, 0.45, 0.2, 0.5 }, width = 2, filled = false,
      left_top = { fm.box[1], fm.box[2] }, right_bottom = { fm.box[3], fm.box[4] }, surface = surface, players = { player }, render_mode = "chart" })
    for _, tw in ipairs(fm.towers) do
      GB.mark(st, rendering.draw_circle, { color = GB.state_color(tw.status), radius = 3, filled = true,
        target = { tw.x, tw.y }, surface = surface, players = { player }, render_mode = "chart" })
    end
    if fm == sel then
      GB.mark(st, rendering.draw_rectangle, { color = { 1, 0.85, 0 }, width = 4, filled = false,
        left_top = { fm.box[1], fm.box[2] }, right_bottom = { fm.box[3], fm.box[4] }, surface = surface, players = { player }, render_mode = "chart" })
    end
    if not box then box = { fm.box[1], fm.box[2], fm.box[3], fm.box[4] }
    else box = { math.min(box[1], fm.box[1]), math.min(box[2], fm.box[2]), math.max(box[3], fm.box[3]), math.max(box[4], fm.box[4]) } end
  end
  if sel then box = sel.box end
  if box and view.map_box ~= table.concat(box, ",") then
    view.map_box = table.concat(box, ",")
    GB.fit(mm, box, player, view.map_w, view.map_h)
  end
end

---------------------------------------------------------------------------
-- Spores Table view (0.4.0): on spore planets the Pollution Table view becomes one page
-- built around three questions: am I safe, where do the spores come from, where do they go.
-- Sources and sinks come from the game's own spore statistics; building counts from the
-- PS scan; nests from GB.raft_bases, re-measured every GB.SO_NESTS ticks while open.
---------------------------------------------------------------------------

GB.SO_NESTS = 600        -- ticks between nest measurements (only while the page is open)
GB.SO_NEAR = 8           -- chunks searched around a nest for the edge of the cloud
GB.SO_HIST = 400         -- nest-distance samples kept per planet (one per measurement)
GB.SO_RED = { 0.92, 0.36, 0.5 }
GB.SO_GREEN = { 0.3, 0.75, 0.5 }

function GB.so_tile(r, label, value, color, tip, w, h, sub)
  local f = r.add { type = "frame", style = "pp_cell", direction = "vertical", tooltip = tip }
  f.style.width = w
  f.style.height = h
  f.style.padding = { 6, 10 }
  local l = f.add { type = "label", caption = label, tooltip = tip }
  l.style.font_color = CLR.LABEL
  local v = f.add { type = "label", caption = value, tooltip = tip }
  v.style.font = "heading-1"
  if color then v.style.font_color = color end
  if sub then
    local s = f.add { type = "label", caption = sub, tooltip = tip }
    s.style.font_color = CLR.LABEL
  end
end

function GB.so_build(f, player, st, surface)
  f.style.padding = { 4, 8, 8, 8 }
  local W, H = TG.TABLE_W - 16, TG.TABLE_H - 12
  local v = { spore = true, sw = GB.spore_world(surface), surface = surface.name, sigs = {}, el = {} }
  st.pt_view = v
  -- banner
  local bf = f.add { type = "frame", style = "pp_cell", direction = "horizontal" }
  bf.style.height = 40
  bf.style.horizontally_stretchable = true
  bf.style.padding = { 4, 12 }
  local bn = bf.add { type = "flow", direction = "horizontal" }
  bn.style.vertical_align = "center"
  bn.style.horizontal_spacing = 10
  bn.style.horizontally_stretchable = true
  v.el.icon = bn.add { type = "sprite", sprite = pick_sprite("utility/warning_icon", "utility/questionmark") }
  v.el.icon.style.size = 24
  v.el.icon.style.stretch_image_to_widget_size = true
  v.el.head = bn.add { type = "label", caption = { "production-plus.so-measuring" }, tooltip = { GB.so_key(v, "so-head-tooltip") } }
  v.el.head.style.font = "heading-2"
  local push = bn.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  v.el.headsub = bn.add { type = "label", caption = "" }

  local LW = math.floor(W * 0.27)
  local RW = LW
  local MW = W - LW - RW - 16
  local HA = math.floor((H - 48) * 0.58)
  local HB = H - 48 - HA - 8
  v.LW, v.RW, v.MW, v.HA, v.HB = LW, RW, MW, HA, HB

  -- left and middle in two rows; the right column (map, nests, sinks) runs the full height
  local outer = f.add { type = "flow", direction = "horizontal" }
  outer.style.horizontal_spacing = 8
  outer.style.top_margin = 8
  local lm = outer.add { type = "flow", direction = "vertical" }
  lm.style.vertical_spacing = 8
  local rc = outer.add { type = "flow", direction = "vertical" }
  rc.style.vertical_spacing = 8
  local r1 = lm.add { type = "flow", direction = "horizontal" }
  r1.style.horizontal_spacing = 8
  -- left: reach and tiles
  local lc = r1.add { type = "flow", direction = "vertical" }
  lc.style.vertical_spacing = 8
  lc.style.width = LW
  v.el.reach = GB.region(lc, "so_reach", LW, 96)
  v.el.tiles = lc.add { type = "table", column_count = 2, name = "so_tiles" }
  v.el.tiles.style.horizontal_spacing = 8
  v.el.tiles.style.vertical_spacing = 8
  v.tile_w = math.floor((LW - 8) / 2)
  v.tile_h = math.floor((HA - 96 - 8 - 16) / 3)
  -- middle: made vs soaked up
  local mid = r1.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
  mid.style.width = MW
  mid.style.height = HA
  mid.style.padding = 8
  local mh = mid.add { type = "flow", direction = "horizontal" }
  mh.style.vertical_align = "center"
  mh.style.horizontal_spacing = 12
  mh.add { type = "label", style = "caption_label", caption = { "production-plus.so-chart" }, tooltip = { GB.so_key(v, "so-chart-tooltip") } }
  local lg = mh.add { type = "label", caption = { GB.so_key(v, "so-chart-legend") }, tooltip = { GB.so_key(v, "so-chart-tooltip") } }
  lg.style.font_color = CLR.LABEL
  add_camera(mid, player, st, 4, "so-main", MW - 16, HA - 16 - 30)
  local r2 = lm.add { type = "flow", direction = "horizontal" }
  r2.style.horizontal_spacing = 8
  v.el.src = GB.region(r2, "so_src", LW, HB, true)
  local cm = r2.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
  cm.style.width = MW
  cm.style.height = HB
  cm.style.padding = 8
  local ch = cm.add { type = "flow", direction = "horizontal" }
  ch.style.vertical_align = "center"
  ch.style.horizontal_spacing = 12
  ch.add { type = "label", style = "caption_label", caption = { "production-plus.so-cloud" }, tooltip = { "production-plus.ph-cloud-tooltip" } }
  v.el.cloudsub = ch.add { type = "label", caption = "" }
  v.el.cloudsub.style.font_color = CLR.LABEL
  add_camera(cm, player, st, 5, "so-cloud", MW - 16, HB - 16 - 30)
  -- right: a bigger map, the nests under it, where the spores go at the bottom
  GB.right_column(v, st, surface, rc, RW, HA + 8 + HB, "so_nests", "so_sink")
  v.el.sink = v.el.low
  GB.so_descs(st, surface.name)
  if not v.sw and st.graphs[4] then st.graphs[4].attacks = surface.name end   -- attack groups as red ticks
end

-- Locale key for this page: pollution planets (Nauvis) have their own wording for some lines.
function GB.so_key(v, key)
  if v.sw then return "production-plus." .. key end
  return "production-plus." .. key .. "-pol"
end

function GB.so_descs(st, sname)
  local cloud = PL.cloud_sprite(game.surfaces[sname])
  local g1, g2 = st.graphs[4], st.graphs[5]
  if g1 then
    g1.signed = false
    g1.brownout = true   -- red fill wherever more is made than soaked up (second line above the first)
    g1.descs = {
      PL.totdesc(sname, 2, { sprite = pick_sprite("virtual-signal/down-arrow", "utility/questionmark"), color = { r = 0.3, g = 0.75, b = 0.5 },
        icon_scale = 0.7, icon_tint = { r = 0.4, g = 0.85, b = 0.55 } }),
      PL.totdesc(sname, 1, { sprite = pick_sprite("virtual-signal/up-arrow", "utility/questionmark"), color = { r = 0.92, g = 0.36, b = 0.5 },
        icon_scale = 0.7, icon_tint = { r = 0.95, g = 0.45, b = 0.55 } }),
    }
    g1.sig, g1.dirty = "so1|" .. sname, true
  end
  if g2 then
    g2.signed = false
    g2.descs = {
      { custom = true, ph = true, pl = true, raw = true, what = "cloud", surface = sname, bkey = "ph|cloud|" .. sname, key = "ph-cloud", field = 1,
        color = { r = 0.55, g = 0.5, b = 0.9 }, sprite = cloud },
    }
    g2.sig, g2.dirty = "so2|" .. sname, true
  end
end

-- Nests on your map with how far each is from the edge of the cloud (chunks; 0 = inside).
-- Cached per player for GB.SO_NESTS ticks; each measurement also goes into the planet's history.
function GB.so_nests(player, st, surface)
  local c = st.so_nests
  if c and c.s == surface.name and game.tick - c.t < GB.SO_NESTS then return c end
  local bases = GB.raft_bases(player, surface)
  local memo = {}
  local function polluted(cx, cy)
    local k = cx .. "," .. cy
    local v = memo[k]
    if v == nil then
      v = false
      pcall(function() v = surface.get_pollution({ cx * 32 + 16, cy * 32 + 16 }) > 0 end)
      memo[k] = v
    end
    return v
  end
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  local inside_sp, total_sp, near = 0, 0, nil
  for _, b in ipairs(bases) do
    inside_sp, total_sp = inside_sp + b.inside, total_sp + b.count
    b.dir = PT.compass(b.x - spawn.x, b.y - spawn.y)
    if b.inside > 0 then
      b.r = 0
    else
      local best
      for _, ck in ipairs(b.chunks or { { math.floor(b.x / 32), math.floor(b.y / 32) } }) do
        local cx, cy = ck[1], ck[2]
        for r = 1, math.min(GB.SO_NEAR, (best or GB.SO_NEAR + 1) - 1) do
          local hit
          for dx = -r, r do
            for dy = -r, r do
              if (dx == -r or dx == r or dy == -r or dy == r) and polluted(cx + dx, cy + dy) then hit = true break end
            end
            if hit then break end
          end
          if hit then best = r break end
        end
      end
      b.r = best
      if best and (not near or best < near.r) then near = b end
    end
  end
  table.sort(bases, function(a, b)
    local ra, rb = a.r or 99, b.r or 99
    if ra ~= rb then return ra < rb end
    return a.dist < b.dist
  end)
  c = { t = game.tick, s = surface.name, list = bases, inside = inside_sp, total = total_sp, near = near }
  st.so_nests = c
  -- history of the nearest distance (for "closer than an hour ago")
  storage.so_hist = storage.so_hist or {}
  local key = GB.key(player.force, surface)
  local h = storage.so_hist[key]
  if not h then h = {}; storage.so_hist[key] = h end
  local last = h[#h]
  if not last or game.tick - last.t >= GB.SO_NESTS then
    h[#h + 1] = { t = game.tick, r = near and near.r or (inside_sp > 0 and 0 or -1) }
    if #h > GB.SO_HIST then table.remove(h, 1) end
  end
  return c
end

-- How the nearest distance moved: (change in chunks, how long ago) against ~1 h back, or nil.
function GB.so_trend(player, surface, now_r)
  local h = storage.so_hist and storage.so_hist[GB.key(player.force, surface)]
  if not (h and now_r) then return nil end
  local pick
  for i = #h, 1, -1 do
    local e = h[i]
    if game.tick - e.t >= 216000 then pick = e break end
    pick = e
  end
  if not pick or game.tick - pick.t < 36000 or pick.r < 0 then return nil end
  return pick.r - now_r, game.tick - pick.t
end

-- Cloud size now and about an hour ago (recorded history).
function GB.so_cloud(surface)
  local c = storage.plc and storage.plc[surface.name]
  local now = c and c.cloud
  local rec = storage.plh and storage.plh[surface.name]
  local ring = rec and rec.one_hour
  local before, ago
  if ring then
    local n = math.floor(game.tick / TICKS_PER_SAMPLE.one_hour)
    for m = n - 300, n - 50 do
      local x = ring[m]
      if x and x[2] then before, ago = x[2], game.tick - m * TICKS_PER_SAMPLE.one_hour break end
    end
  end
  return now, before, ago
end

function GB.so_kind(name)
  if prototypes.tile[name] then return "ground" end
  local p = prototypes.entity[name]
  if p then
    if p.type == "unit-spawner" then return "nests" end
    if p.type == "tree" or p.type == "plant" or p.type == "simple-entity" then return "plants" end
  end
  return "other"
end

function GB.so_refresh(player, st)
  local v = st.pt_view
  if not (v and v.el.head and v.el.head.valid) then return end
  local surface = game.surfaces[v.surface]
  if not surface then return end
  local ok, err = pcall(GB.so_fill, player, st, v, surface)
  if not ok then log("production-plus: " .. tostring(err)) end
end

function GB.so_fill(player, st, v, surface)
  local force = player.force
  local data = PS.get(force, surface)
  local E, A, sp_abs = 0, 0, 0
  local emit, sinks = {}, { ground = { v = 0, m = {} }, plants = { v = 0, m = {} }, nests = { v = 0, m = {} }, other = { v = 0, m = {} } }
  for _, r in ipairs(st.raw_list or {}) do
    E, A = E + r.p, A + r.c
    if r.c > EPS then
      local k = GB.so_kind(r.name)
      local s = sinks[k]
      s.v = s.v + r.c
      s.m[#s.m + 1] = r
      if k == "nests" then sp_abs = sp_abs + r.c end
    end
    if r.p > EPS and PT.matches(player, st, "pollution", r.name) then emit[#emit + 1] = r end
  end
  table.sort(emit, function(a, b) if a.p ~= b.p then return a.p > b.p end return a.name < b.name end)
  local net = E - A
  local nests = GB.so_nests(player, st, surface)
  local near = nests.near
  local near_r = near and near.r
  local d_r, d_ago = GB.so_trend(player, surface, nests.inside > 0 and 0 or near_r)
  local tot_ok, total = pcall(function() return surface.get_total_pollution() end)
  local cnow, cbefore, cago = GB.so_cloud(surface)
  local peaceful, expansion = false, true
  pcall(function() peaceful = surface.peaceful_mode end)
  pcall(function() expansion = game.map_settings.enemy_expansion.enabled end)
  -- attack groups (recorded) and the pressure absorption pays for
  local list = storage.pla and storage.pla[surface.name]
  local last = list and list[#list]
  local hour = 0
  if list then
    for i = #list, 1, -1 do
      if game.tick - list[i].t > 216000 then break end
      hour = hour + 1
    end
  end
  local _, pollutant = PL.cloud_sprite(surface)
  local cost = PL.cost(surface, pollutant)
  local biters = (cost and sp_abs > 0.05) and sp_abs / cost or 0

  -- banner
  local sev, head, sub
  local growing = net > 0.5
  local trend = growing and { "production-plus.so-a-growing", fmt_net(net) } or (net < -0.5 and { "production-plus.so-a-shrinking", fmt_net(net) } or { "production-plus.so-a-steady" })
  if peaceful then
    sev, head = 0, { GB.so_key(v, "so-h-peaceful") }
    sub = { "", trend, "  ·  ", { GB.so_key(v, "so-s-inside"), nests.inside }, "  ·  ",
      expansion and { "production-plus.so-s-expansion-on" } or { "production-plus.so-s-expansion-off" } }
  elseif sp_abs > 0.05 or hour > 0 or (v.sw and nests.inside > 0) then
    sev, head = 2, { GB.so_key(v, "so-h-attack") }
    sub = v.sw and { "production-plus.so-s-attack", nests.inside, fmt_amount(sp_abs) }
      or { "production-plus.so-s-attack-pol", string.format(biters >= 10 and "%.0f" or "%.1f", biters), hour }
  elseif nests.inside > 0 then
    sev, head = 1, { "production-plus.so-h-inside-pol" }
    sub = { "", trend, "  ·  ", { GB.so_key(v, "so-s-inside"), nests.inside } }
  elseif near_r and (near_r <= 3 or (growing and near_r <= GB.SO_NEAR)) then
    sev = 1
    head = growing and { GB.so_key(v, "so-h-growing") } or { GB.so_key(v, "so-h-close") }
  else
    sev = 0
    head = growing and { GB.so_key(v, "so-h-safe-growing") } or { GB.so_key(v, "so-h-safe") }
  end
  if not sub then
    if near_r then
      sub = { "", { GB.so_key(v, "so-s-edge"), near_r, near.dir } }
      if d_r and d_r ~= 0 then
        sub[#sub + 1] = "  ·  "
        sub[#sub + 1] = d_r > 0 and { "production-plus.so-s-closer", d_r, PL.ago(d_ago) } or { "production-plus.so-s-farther", -d_r, PL.ago(d_ago) }
      end
    else
      sub = { GB.so_key(v, "so-s-none"), GB.SO_NEAR }
    end
  end
  local col = sev == 2 and GB.STATE.bad or (sev == 1 and GB.STATE.warn or GB.STATE.ok)
  v.el.head.caption = head
  v.el.head.style.font_color = col
  v.el.headsub.caption = sub
  v.el.headsub.style.font_color = col
  if peaceful then sev = 0 end
  v.el.icon.sprite = sev == 0 and pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark")
    or (sev == 1 and pick_sprite("utility/warning_icon", "utility/questionmark") or pick_sprite("utility/danger_icon", "utility/warning_icon"))

  -- reach meter (spores) or attack pressure (pollution)
  if not v.sw then
    GB.put(v, "reach", v.el.reach, function(r)
      GB.caption(r, { "production-plus.so-pressure" })
      local row = r.add { type = "flow", direction = "horizontal" }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.style.top_margin = 4
      local b = row.add { type = "label", caption = peaceful and { "production-plus.so-peaceful-short" }
        or { "production-plus.so-biters", string.format(biters >= 10 and "%.0f" or "%.1f", biters) }, tooltip = { "production-plus.so-pressure-tooltip" } }
      b.style.font = "heading-1"
      b.style.font_color = peaceful and CLR.WHITE or (biters > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN)
      local h = row.add { type = "label", caption = { "production-plus.ph-a-groups", hour } }
      h.style.font_color = CLR.LABEL
      local row2 = r.add { type = "flow", direction = "horizontal" }
      row2.style.vertical_align = "center"
      row2.style.horizontal_spacing = 8
      local l = row2.add { type = "label", caption = last and { "production-plus.ph-last", PL.ago(game.tick - last.t) } or { "production-plus.ph-last-none" } }
      l.style.font_color = CLR.LABEL
      if last then
        row2.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/search_icon", "utility/questionmark"),
          tooltip = { "production-plus.ph-last-tooltip" }, tags = { pp = "ph_attack", x = last.x, y = last.y, s = surface.name } }.style.size = 24
      end
    end)
  else GB.put(v, "reach", v.el.reach, function(r)
    GB.caption(r, { "production-plus.so-reach" })
    local row = r.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.style.top_margin = 6
    local l = row.add { type = "label", caption = { "production-plus.so-reach-edge" }, tooltip = { "production-plus.so-reach-tooltip" } }
    l.style.font_color = CLR.LABEL
    local reach = nests.inside > 0 and 1 or (near_r and (1 - near_r / (GB.SO_NEAR + 1)) or 0.04)
    local b = row.add { type = "progressbar", value = reach, tooltip = { "production-plus.so-reach-tooltip" } }
    b.style.width = math.max(60, v.LW - 16 - 200)
    b.style.color = col
    row.add { type = "sprite", sprite = GB.raft_sprite(), tooltip = { "production-plus.so-reach-tooltip" } }
    local d = row.add { type = "label", tooltip = { "production-plus.so-reach-tooltip" },
      caption = nests.inside > 0 and { "production-plus.so-in-cloud" }
        or (near_r and { "production-plus.so-chunks", near_r } or { "production-plus.so-far", GB.SO_NEAR }) }
    d.style.font = "default-bold"
    d.style.font_color = col
  end) end

  -- tiles
  local nc = math.abs(net) < 0.05 and CLR.WHITE or (net > 0 and CLR.COLOR_RED or CLR.COLOR_GREEN)
  GB.put(v, "tiles", v.el.tiles, function(r)
    local w, h = v.tile_w, v.tile_h
    GB.so_tile(r, { "production-plus.so-t-made" }, fmt_amount(E), GB.SO_RED, { GB.so_key(v, "so-t-made-tooltip") }, w, h)
    GB.so_tile(r, { "production-plus.so-t-soaked" }, fmt_amount(A), GB.SO_GREEN, { GB.so_key(v, "so-t-soaked-tooltip") }, w, h)
    GB.so_tile(r, { "production-plus.so-t-left" }, fmt_net(net), nc, { "production-plus.so-t-left-tooltip" }, w, h,
      net > 0.5 and { "production-plus.so-growing" } or (net < -0.5 and { "production-plus.so-shrinking" } or { "production-plus.so-steady" }))
    GB.so_tile(r, { "production-plus.so-t-surface" }, tot_ok and short(total or 0) or "?", nil, { "production-plus.ph-surface-tooltip" }, w, h)
    GB.so_tile(r, { "production-plus.so-t-cloud" }, cnow and { "production-plus.so-chunks-text", PT.int(cnow) } or { "production-plus.ph-measuring" }, nil,
      { "production-plus.ph-cloud-tooltip" }, w, h)
    GB.so_tile(r, { GB.so_key(v, "so-t-inside") }, { "production-plus.pt-inside-n", nests.inside, nests.total },
      nests.inside == 0 and CLR.COLOR_GREEN or ((peaceful or (not v.sw and sp_abs <= 0.05)) and GB.STATE.warn or CLR.COLOR_RED),
      { GB.so_key(v, "so-t-inside-tooltip") }, w, h)
  end)

  -- cloud size, this hour
  if cnow and cbefore then
    local d = cnow - cbefore
    v.el.cloudsub.caption = { "production-plus.so-cloud-sub", PT.int(cbefore), PT.int(cnow), (d >= 0 and "+" or "") .. PT.int(d), PL.ago(cago) }
  elseif cnow then
    v.el.cloudsub.caption = { "production-plus.so-cloud-now", PT.int(cnow) }
  else
    v.el.cloudsub.caption = { "production-plus.ph-measuring" }
  end

  -- where the spores come from
  local makes = {}
  if data then
    for pk, users in pairs(data.prod or {}) do
      local kind, name = pk:match("^(%a+)|(.*)$")
      for n in pairs(users) do
        makes[n] = makes[n] or {}
        if #makes[n] < 4 and kind then makes[n][#makes[n] + 1] = (kind == "items" and "[item=" or "[fluid=") .. name .. "]" end
      end
    end
  end
  GB.put(v, "src", v.el.src, function(r)
    GB.caption(r, { GB.so_key(v, "so-src") }, { "production-plus.so-src-hint" })
    if #emit == 0 then
      local l = r.add { type = "label", caption = (st.search and E > EPS) and { "production-plus.search-no-match", st.search } or { "production-plus.so-src-none" } }
      l.style.font_color = CLR.LABEL
      l.style.single_line = false
      l.style.maximal_width = v.LW - 40
    end
    local t = r.add { type = "table", column_count = 5 }
    t.style.horizontal_spacing = 8
    t.style.vertical_spacing = 6
    t.style.top_margin = 6
    for i = 1, math.min(30, #emit) do
      local e = emit[i]
      local s = data and data.src[e.name]
      local tip = { "", { "production-plus.so-src-tip", fmt_amount(e.p), fmt_share(e.p, E) } }
      if s and s.n > 0 then tip[#tip + 1] = { "production-plus.so-src-tip-n", PT.int(s.n), fmt_amount(e.p / s.n) } end
      if makes[e.name] and #makes[e.name] > 0 then tip[#tip + 1] = { "production-plus.so-src-tip-makes", table.concat(makes[e.name], " ") } end
      t.add { type = "sprite", sprite = KIND.sprite("pollution", e.name), tooltip = tip }
      local nm = t.add { type = "label", caption = (s and s.n > 0) and { "production-plus.so-src-name", PT.lname("pollution", e.name), PT.int(s.n) }
        or PT.lname("pollution", e.name), tooltip = tip }
      nm.style.width = math.max(80, v.LW - 16 - 24 - 70 - 60 - 28 - 4 * 8 - 16)
      local val = t.add { type = "label", caption = fmt_amount(e.p), tooltip = tip }
      val.style.width = 70
      val.style.horizontal_align = "right"
      local b = t.add { type = "progressbar", value = E > EPS and e.p / E or 0, tooltip = tip }
      b.style.width = 60
      b.style.color = GB.SO_RED
      if s and s.n > 0 then
        t.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/search_icon", "utility/questionmark"),
          tags = { pp = "pt_find", name = e.name }, tooltip = { "production-plus.pt-find-tooltip" } }.style.size = 24
      else
        t.add { type = "empty-widget" }.style.width = 24
      end
    end
  end)

  -- where they go: every absorber the game reports, biggest first (nests stand out in red)
  local abs = {}
  for k, sk in pairs(sinks) do for _, r in ipairs(sk.m) do abs[#abs + 1] = { r = r, k = k } end end
  table.sort(abs, function(a, b) if a.r.c ~= b.r.c then return a.r.c > b.r.c end return a.r.name < b.r.name end)
  GB.put(v, "sink", v.el.sink, function(r)
    GB.caption(r, { "production-plus.so-sink" }, { "production-plus.so-sink-hint" })
    if #abs == 0 then
      local l = r.add { type = "label", caption = { "production-plus.so-sink-none" } }
      l.style.font_color = CLR.LABEL
    end
    local t = r.add { type = "table", column_count = 4 }
    t.style.horizontal_spacing = 8
    t.style.vertical_spacing = 6
    t.style.top_margin = 6
    for i = 1, math.min(30, #abs) do
      local a = abs[i]
      local nest = a.k == "nests"
      local tip = { "", { "production-plus.so-sink-tip", fmt_amount(a.r.c), fmt_share(a.r.c, A) }, "\n",
        { GB.so_key(v, "so-sink-" .. a.k .. "-tooltip") } }
      t.add { type = "sprite", sprite = KIND.sprite("pollution", a.r.name), tooltip = tip }
      local nm = t.add { type = "label", caption = PT.lname("pollution", a.r.name), tooltip = tip }
      nm.style.width = math.max(80, v.RW - 16 - 24 - 70 - 80 - 3 * 8 - 16)
      if nest then nm.style.font_color = CLR.COLOR_RED end
      local val = t.add { type = "label", caption = fmt_amount(a.r.c), tooltip = tip }
      val.style.width = 70
      val.style.horizontal_align = "right"
      if nest then val.style.font_color = CLR.COLOR_RED end
      local b = t.add { type = "progressbar", value = A > EPS and a.r.c / A or 0, tooltip = tip }
      b.style.width = 80
      b.style.color = nest and GB.STATE.bad or GB.SO_GREEN
    end
  end)

  -- nearest nests: click a row to show it on the map (as on the Enemy tab)
  local sel = st.en_sel
  local seli
  for i, b in ipairs(nests.list) do if sel and math.abs(b.x - sel[1]) < 8 and math.abs(b.y - sel[2]) < 8 then seli = i end end
  if not seli then st.en_sel = nil end
  GB.put(v, "nests", v.el.nests, function(r)
    GB.caption(r, { GB.so_key(v, "so-nests") }, { GB.so_key(v, "so-nests-hint"), nests.total })
    if #nests.list == 0 then
      local l = r.add { type = "label", caption = { GB.so_key(v, "so-nests-none") } }
      l.style.font_color = CLR.LABEL
    end
    GB.nest_rows(r, v, st, surface, player, nests, seli, false)
  end)

  GB.en_map(player, st, v, surface, nests, seli)

end

function GB.raft_sprite()
  return pick_sprite(GB.RAFT_SPRITES[1], GB.RAFT_SPRITES[2], GB.RAFT_SPRITES[3], GB.RAFT_SPRITES[4], "utility/questionmark")
end

-- Nests on the page's map: red inside the cloud, amber within 3 chunks, grey further out.
function GB.so_map(player, st, v, surface, nests)
  local mm = v.el.map
  if not (mm and mm.valid) then return end
  if v.marks_t == nests.t then return end
  v.marks_t = nests.t
  GB.clear_marks(st)
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  local box = { spawn.x - 64, spawn.y - 64, spawn.x + 64, spawn.y + 64 }
  for i, b in ipairs(nests.list) do
    local c = b.r == 0 and { 0.95, 0.3, 0.28 } or ((b.r and b.r <= 3) and { 0.95, 0.75, 0.25 } or { 0.6, 0.6, 0.6 })
    GB.mark(st, rendering.draw_circle, { color = c, radius = math.max(8, (b.x2 - b.x1) / 2 + 6), width = 6, filled = false,
      target = { b.x, b.y }, surface = surface, players = { player }, render_mode = "chart" })
    if i <= 5 then
      box = { math.min(box[1], b.x1 - 32), math.min(box[2], b.y1 - 32), math.max(box[3], b.x2 + 32), math.max(box[4], b.y2 + 32) }
    end
  end
  local sig = table.concat(box, ",")
  if v.map_box ~= sig then
    v.map_box = sig
    GB.fit(mm, box, player, v.map_w, v.map_h)
  end
end

---------------------------------------------------------------------------
-- Pollution tab name on spore planets, and the Enemy tab there
---------------------------------------------------------------------------

function GB.pollutant(surface)
  local name, loc
  pcall(function()
    local pt = surface and surface.pollutant_type
    if pt then name, loc = pt.name, pt.localised_name end
  end)
  return name, loc
end

function GB.pol_caption(surface)
  local name, loc = GB.pollutant(surface)
  if name == "spores" then return { "production-plus.spores" } end
  if name and name ~= "pollution" and loc then return loc end
  return { "production-plus.pollution" }
end

function GB.spore_world(surface)
  local name = GB.pollutant(surface)
  if not name or name == "pollution" then return false end
  local ok, n = pcall(function() return surface.count_entities_filtered { type = "unit-spawner", limit = 1 } end)
  return ok and n and n > 0
end

-- Spores a spawner needs to send its cheapest unit.
function GB.unit_cost(proto, pollutant)
  GB.cost_c = GB.cost_c or {}
  local c = GB.cost_c[proto.name]
  if c == nil then
    c = false
    pcall(function()
      for _, ru in ipairs(proto.result_units or {}) do
        local up = prototypes.entity[ru.unit or ru[1]]
        local a = up and up.absorptions_to_join_attack and up.absorptions_to_join_attack[pollutant]
        if a and a > 0 and (not c or a < c) then c = a end
      end
    end)
    GB.cost_c[proto.name] = c
  end
  return c or nil
end

function GB.rafts(player, surface, keep)
  local pollutant = GB.pollutant(surface)
  local list = surface.find_entities_filtered { type = "unit-spawner" }
  local d = GB.data()
  local now = game.tick
  local out = {}
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  for _, s in ipairs(list) do
    if s.valid and s.force ~= player.force then
      local ab = 0
      pcall(function() ab = s.absorbed_pollution or 0 end)
      local un = s.unit_number
      local prev = d.sp[un]
      local rate = 0
      if prev and now > prev.t then
        local dv = ab - prev.v
        rate = dv > 0 and dv / ((now - prev.t) / 3600) or (prev.rate or 0)
      end
      d.sp[un] = { v = ab, t = now, rate = rate }
      local p = s.position
      local dx, dy = p.x - spawn.x, p.y - spawn.y
      local units = 0
      pcall(function() units = #s.units end)
      local cost = GB.unit_cost(s.prototype, pollutant)
      out[#out + 1] = { e = s, un = un, x = p.x, y = p.y, name = s.name, absorbed = ab, rate = rate, units = units,
        send = cost and math.floor(ab / cost) or nil, dist = math.sqrt(dx * dx + dy * dy) }
    end
  end
  local fed = {}
  for _, r in ipairs(out) do if r.absorbed > 0 or r.rate > 0 then fed[#fed + 1] = r end end
  if #fed > 0 then
    table.sort(fed, function(a, b) return a.absorbed > b.absorbed end)
  else
    table.sort(out, function(a, b) return a.dist < b.dist end)
    for k = 1, math.min(10, #out) do fed[k] = out[k] end
  end
  for k = #fed, 31, -1 do fed[k] = nil end
  if keep then
    local have = false
    for _, r in ipairs(fed) do if r.un == keep then have = true end end
    if not have then for _, r in ipairs(out) do if r.un == keep then table.insert(fed, 1, r) end end end
  end
  return fed, #out
end

function GB.last_wave(surface)
  local list = storage.pla and storage.pla[surface.name]
  local w = list and list[#list]
  if not w then return nil end
  local parts = { "" }
  if w.m then
    local names = {}
    for k, v in pairs(w.m) do names[#names + 1] = { k, v } end
    table.sort(names, function(a, b) return a[2] > b[2] end)
    for i, x in ipairs(names) do
      if i > 4 then break end
      if i > 1 then parts[#parts + 1] = ", " end
      parts[#parts + 1] = x[2] .. "× [entity=" .. x[1] .. "]"
    end
  else
    parts[#parts + 1] = { "production-plus.gb-wave-n", w.n or 0 }
  end
  return { "production-plus.gb-wave", parts, GB.fmt_dur(game.tick - w.t) }
end

function GB.enemy_build(f, player, st, surface)
  GB.clear_marks(st)
  local view = { surface = surface.name, gb = true, sigs = {}, el = {} }
  st.evo_view = view
  local sub = f.children[1]
  if sub then
    local s = sub.add { type = "label", caption = "", index = math.min(2, #sub.children + 1) }
    s.style.left_margin = 24
    s.style.font_color = CLR.LABEL
    view.el.sub = s
  end
  local W = TG.TABLE_W - 16
  local H = TG.TABLE_H - 52
  local body = f.add { type = "flow", direction = "horizontal" }
  body.style.horizontal_spacing = 8
  body.style.padding = { 0, 8, 8, 8 }
  local lw = math.floor((W - 8) * 0.5)
  view.el.list = GB.region(body, "gb_rafts", lw, H, true)
  local mm = GB.map_frame(body, surface.index, W - 8 - lw, H)
  view.el.map = mm
  view.map_w, view.map_h = W - 8 - lw - 4, H - 4
  view.lw = lw
  GB.enemy_refresh(player, st)
end

function GB.enemy_refresh(player, st, now)
  local view = st.evo_view
  if not (view and view.gb) then return end
  -- every 5 s on its own (a planet can have many rafts); at once after a click
  if not now and view.t and game.tick - view.t < 300 then return end
  view.t = game.tick
  local surface = game.surfaces[view.surface]
  if not surface then return end
  local rafts, total = GB.rafts(player, surface, st.gb_raft)
  view.rafts = rafts
  local sel
  for i, r in ipairs(rafts) do if r.un == st.gb_raft then sel = i end end
  if not sel then st.gb_raft = nil end
  if view.el.sub and view.el.sub.valid then
    local fed = 0
    for _, r in ipairs(rafts) do if r.absorbed > 0 then fed = fed + 1 end end
    view.el.sub.caption = { "", { "production-plus.gb-rafts-sub", fed, total }, "   ", GB.last_wave(surface) or { "production-plus.gb-wave-none" } }
  end
  GB.put(view, "list", view.el.list, function(r)
    local hdr = r.add { type = "flow", direction = "horizontal" }
    hdr.style.horizontal_spacing = 8
    for _, c in ipairs({ { "raft", 240 }, { "spores", 180 }, { "units", 70 }, { "send", 110 } }) do
      local l = hdr.add { type = "label", style = "caption_label", caption = { "production-plus.gb-col-" .. c[1] },
        tooltip = { "production-plus.gb-col-" .. c[1] .. "-tooltip" } }
      l.style.width = c[2]
    end
    if #rafts == 0 then
      local l = r.add { type = "label", caption = { "production-plus.gb-rafts-none" } }
      l.style.font_color = CLR.LABEL
    end
    for i, x in ipairs(rafts) do
      local on = st.gb_raft == x.un
      local fr = r.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = { pp = "gb_raft", un = x.un } }
      fr.style.horizontally_stretchable = true
      local row = fr.add { type = "flow", direction = "horizontal", tags = { pp = "gb_raft", un = x.un } }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      local nm = row.add { type = "label", tags = { pp = "gb_raft", un = x.un },
        caption = { "", "[entity=" .. x.name .. "] ", net_place(player, { cx = x.x, cy = x.y, surface = view.surface }) } }
      nm.style.width = 240
      local sp = row.add { type = "label", tags = { pp = "gb_raft", un = x.un },
        caption = { "production-plus.gb-spores", short(x.absorbed), short(x.rate) } }
      sp.style.width = 180
      local u = row.add { type = "label", caption = tostring(x.units), tags = { pp = "gb_raft", un = x.un } }
      u.style.width = 70
      local s = row.add { type = "label", caption = x.send and ("≈ " .. x.send) or "—", tags = { pp = "gb_raft", un = x.un } }
      s.style.width = 110
      local col = (x.send or 0) >= 10 and GB.STATE.bad or ((x.send or 0) >= 3 and GB.STATE.warn or nil)
      for _, l in ipairs({ nm, sp, u, s }) do
        if on then l.style.font_color = CLR.SELECTED_TEXT elseif l == s and col then l.style.font_color = col end
      end
      row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/center", "utility/search_icon"),
        tags = { pp = "gb_go", x = x.x, y = x.y }, tooltip = { "production-plus.gb-go-tooltip" } }
    end
  end)
  GB.enemy_map(player, st, view)
end

-- The selected raft (or the most fed one) with the spore cloud around it.
function GB.enemy_map(player, st, view)
  local mm = view.el.map
  if not (mm and mm.valid) then return end
  GB.clear_marks(st)
  local surface = game.surfaces[view.surface]
  local r
  for _, x in ipairs(view.rafts or {}) do if x.un == st.gb_raft then r = x end end
  r = r or (view.rafts or {})[1]
  if not r then return end
  local cx, cy = math.floor(r.x / 32), math.floor(r.y / 32)
  local cells, max = {}, 0
  for dx = -7, 7 do
    for dy = -7, 7 do
      local p = 0
      pcall(function() p = surface.get_pollution({ (cx + dx) * 32 + 16, (cy + dy) * 32 + 16 }) end)
      if p > 0 then cells[#cells + 1] = { cx + dx, cy + dy, p }; if p > max then max = p end end
    end
  end
  for _, c in ipairs(cells) do
    local a = 0.08 + 0.4 * c[3] / max
    GB.mark(st, rendering.draw_rectangle, { color = { 0.55 * a, 0.35 * a, 0.75 * a, a }, filled = true,
      left_top = { c[1] * 32, c[2] * 32 }, right_bottom = { c[1] * 32 + 32, c[2] * 32 + 32 }, surface = surface, players = { player }, render_mode = "chart" })
  end
  for _, x in ipairs(view.rafts or {}) do
    GB.mark(st, rendering.draw_circle, { color = x == r and { 1, 0.85, 0 } or { 1, 0.4, 0.35 }, radius = x == r and 6 or 3,
      filled = x ~= r, width = 4, target = { x.x, x.y }, surface = surface, players = { player }, render_mode = "chart" })
  end
  local box = { r.x - 160, r.y - 160, r.x + 160, r.y + 160 }
  if view.map_box ~= table.concat(box, ",") then
    view.map_box = table.concat(box, ",")
    GB.fit(mm, box, player, view.map_w, view.map_h)
  end
end

---------------------------------------------------------------------------
-- Enemy tab (0.4.0): one page on every planet with nests (Vulcanus keeps its territories).
-- Banner, evolution and what drives it, the evolution graph, the nests on a map with a list,
-- expansion, stages and attacks. Wording follows the planet: egg rafts and spores on Gleba,
-- biter nests and pollution elsewhere.
---------------------------------------------------------------------------

function GB.en_build(f, player, st, surface)
  GB.clear_marks(st)
  f.style.padding = { 4, 8, 8, 8 }
  local W, H = TG.TABLE_W - 16, TG.TABLE_H - 12
  local v = { en = true, sw = GB.raft_world(surface), surface = surface.name, sigs = {}, el = {} }
  st.evo_view = v
  local bf = f.add { type = "frame", style = "pp_cell", direction = "horizontal" }
  bf.style.height = 40
  bf.style.horizontally_stretchable = true
  bf.style.padding = { 4, 12 }
  local bn = bf.add { type = "flow", direction = "horizontal" }
  bn.style.vertical_align = "center"
  bn.style.horizontal_spacing = 10
  bn.style.horizontally_stretchable = true
  v.el.icon = bn.add { type = "sprite", sprite = pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark") }
  v.el.icon.style.size = 24
  v.el.icon.style.stretch_image_to_widget_size = true
  v.el.head = bn.add { type = "label", caption = { "production-plus.so-measuring" }, tooltip = { GB.so_key(v, "en-head-tooltip") } }
  v.el.head.style.font = "heading-2"
  local push = bn.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  v.el.headsub = bn.add { type = "label", caption = "" }

  local LW = math.floor(W * 0.27)
  local RW = LW
  local MW = W - LW - RW - 16
  local HA = math.floor((H - 48) * 0.55)
  local HB = H - 48 - HA - 8
  v.LW, v.RW, v.MW = LW, RW, MW

  local outer = f.add { type = "flow", direction = "horizontal" }
  outer.style.horizontal_spacing = 8
  outer.style.top_margin = 8
  local lm = outer.add { type = "flow", direction = "vertical" }
  lm.style.vertical_spacing = 8
  local rc = outer.add { type = "flow", direction = "vertical" }
  rc.style.vertical_spacing = 8
  local r1 = lm.add { type = "flow", direction = "horizontal" }
  r1.style.horizontal_spacing = 8
  v.el.evo = GB.region(r1, "en_evo", LW, HA, true)
  local mid = r1.add { type = "frame", style = "inside_shallow_frame", direction = "vertical" }
  mid.style.width = MW
  mid.style.height = HA
  mid.style.padding = 8
  local mh = mid.add { type = "flow", direction = "horizontal" }
  mh.style.vertical_align = "center"
  mh.style.horizontal_spacing = 12
  mh.add { type = "label", style = "caption_label", caption = { "production-plus.evolution-heading" } }
  local lg = mh.add { type = "label", caption = { "production-plus.en-graph-legend" }, tooltip = { "production-plus.en-graph-tooltip" } }
  lg.style.font_color = CLR.LABEL
  add_camera(mid, player, st, 4, "evolution", MW - 16, HA - 16 - 30)
  local g = st.graphs[4]
  g.unit = "%"
  g.attacks = surface.name
  g.descs = { { custom = true, evo = true, surface = surface.name, bkey = "evo|" .. surface.name, key = "evo", field = 1,
    sprite = v.sw and GB.raft_sprite() or pick_sprite("entity/small-biter", "utility/questionmark") } }
  g.sig, g.dirty = "evo|" .. surface.name, true
  -- dashed lines where a new unit starts appearing
  g.stages = {}
  for _, lane in ipairs(EV.lanes(surface)) do
    if lane.kind == "units" then
      for _, u in ipairs(lane.entries) do
        if u.start > 0 then g.stages[#g.stages + 1] = { v = u.start * 100, label = { "", string.format("%d%%: ", math.floor(u.start * 100 + 0.5)), EV.name(u.name) } } end
      end
    end
  end
  table.sort(g.stages, function(a, b) return a.v < b.v end)
  local r2 = lm.add { type = "flow", direction = "horizontal" }
  r2.style.horizontal_spacing = 8
  v.el.exp = GB.region(r2, "en_exp", LW, HB, true)
  v.el.stages = GB.region(r2, "en_stages", MW, HB, true)
  GB.right_column(v, st, surface, rc, RW, HA + 8 + HB, "en_nests", "en_att")
  v.el.att = v.el.low
  GB.en_refresh(player, st)
end

-- Pollution (or spores) nests took in over the last minute, per minute, from the game's statistics.
function GB.en_absorbed(surface)
  local s, sum = nil, 0
  pcall(function() s = game.get_pollution_statistics(surface) end)
  if not s then return 0 end
  local idx = defines.flow_precision_index.one_minute
  pcall(function()
    for name in pairs(s.output_counts) do
      local p = prototypes.entity[name]
      if p and p.type == "unit-spawner" then
        sum = sum + s.get_flow_count { name = name, category = "output", precision_index = idx, count = true }
      end
    end
  end)
  return sum
end

-- Next unit (any spawner type) after evolution e: name, start (0..1), or nil.
function GB.en_next(surface, e)
  local best
  for _, lane in ipairs(EV.lanes(surface)) do
    if lane.kind == "units" then
      for _, u in ipairs(lane.entries) do
        if u.start > e + 1e-9 and (not best or u.start < best.start) then best = u end
      end
    end
  end
  return best
end

-- Your defences, scanned while the Enemy page is open (once a minute): turrets and how many
-- are low on ammo, artillery and how many nest bases it reaches, walls, and the side (from
-- spawn) with nests but the fewest turrets.
GB.LOW_AMMO = 10
function GB.en_defense(player, st, surface, nests)
  local c = st.en_def
  if c and c.s == surface.name and game.tick - c.t < 3600 then return c end
  local force = player.force
  local out = { s = surface.name, t = game.tick, turrets = 0, low = 0, arty = 0, reach = 0, walls = 0 }
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = force.get_spawn_position(surface) end)
  local per = {}
  local list = {}
  pcall(function() list = surface.find_entities_filtered { force = force, type = { "ammo-turret", "electric-turret", "fluid-turret" } } end)
  for _, e in ipairs(list) do
    if e.valid then
      out.turrets = out.turrets + 1
      local p = e.position
      local d = PT.compass(p.x - spawn.x, p.y - spawn.y)
      per[d] = (per[d] or 0) + 1
      if e.type == "ammo-turret" then
        local n = 0
        pcall(function() n = e.get_inventory(defines.inventory.turret_ammo).get_item_count() end)
        if n < GB.LOW_AMMO then out.low = out.low + 1 end
      end
    end
  end
  local arty = {}
  pcall(function() arty = surface.find_entities_filtered { force = force, type = { "artillery-turret", "artillery-wagon" } } end)
  local bonus = 0
  pcall(function() bonus = force.artillery_range_modifier or 0 end)
  local reached = {}
  for _, e in ipairs(arty) do
    if e.valid then
      out.arty = out.arty + 1
      local r = 0
      pcall(function()
        local ap = e.prototype.attack_parameters or (e.prototype.guns and next(e.prototype.guns) and select(2, next(e.prototype.guns)).attack_parameters)
        r = (ap and ap.range or 0) * (1 + bonus)
      end)
      local p = e.position
      for i, b in ipairs(nests.list) do
        if not reached[i] and (b.x - p.x) ^ 2 + (b.y - p.y) ^ 2 <= r * r then reached[i] = true; out.reach = out.reach + 1 end
      end
    end
  end
  pcall(function() out.walls = surface.count_entities_filtered { force = force, type = "wall" } end)
  local sides = {}
  for _, b in ipairs(nests.list) do if b.r and b.r <= 3 then sides[b.dir] = true end end
  if not next(sides) then for i = 1, math.min(10, #nests.list) do sides[nests.list[i].dir] = true end end
  for d in pairs(sides) do
    local n = per[d] or 0
    if not out.weak or n < out.weak_n then out.weak, out.weak_n = d, n end
  end
  st.en_def = out
  return out
end

-- Kills and losses from the game's kill statistics (input: what you killed, output: what you lost).
function GB.en_kills(player, surface)
  local out = { units = 0, units_h = 0, nests = 0, nests_h = 0, lost = 0, lost_h = 0, most_n = 0 }
  local s
  pcall(function() s = player.force.get_kill_count_statistics(surface) end)
  if not s then return out end
  local idx = defines.flow_precision_index.one_hour
  pcall(function()
    for name in pairs(s.input_counts) do
      local p = prototypes.entity[name]
      local all = s.get_input_count(name)
      local hr = s.get_flow_count { name = name, category = "input", precision_index = idx, count = true }
      if p and p.type == "unit-spawner" then out.nests, out.nests_h = out.nests + all, out.nests_h + hr
      elseif p and (p.type == "unit" or p.type == "spider-unit" or p.type == "segmented-unit" or p.type == "turret") then
        out.units, out.units_h = out.units + all, out.units_h + hr
      end
    end
    for name in pairs(s.output_counts) do
      local all = s.get_output_count(name)
      out.lost = out.lost + all
      out.lost_h = out.lost_h + s.get_flow_count { name = name, category = "output", precision_index = idx, count = true }
      if all > out.most_n and prototypes.entity[name] then out.most, out.most_n = name, all end
    end
  end)
  return out
end

function GB.en_kv(t, key, value, color, tip)
  local k = t.add { type = "label", caption = key, tooltip = tip }
  k.style.font_color = CLR.LABEL
  local l = t.add { type = "label", caption = value, tooltip = tip }
  l.style.horizontal_align = "right"
  l.style.font = "default-bold"
  if color then l.style.font_color = color end
  return l
end

function GB.en_refresh(player, st)
  local v = st.evo_view
  if not (v and v.en and v.el.head and v.el.head.valid) then return end
  local surface = game.surfaces[v.surface]
  if not surface then return end
  local ok, err = pcall(GB.en_fill, player, st, v, surface)
  if not ok then log("production-plus: " .. tostring(err)) end
end

function GB.en_fill(player, st, v, surface)
  local e = EV.read(surface) or 0
  local nests = GB.so_nests(player, st, surface)
  local peaceful, expansion = false, true
  pcall(function() peaceful = surface.peaceful_mode end)
  pcall(function() expansion = game.map_settings.enemy_expansion.enabled end)
  local list = storage.pla and storage.pla[surface.name]
  local last = list and list[#list]
  local hour = 0
  if list then
    for i = #list, 1, -1 do
      if game.tick - list[i].t > 216000 then break end
      hour = hour + 1
    end
  end
  local sp_abs = PL.relevant(surface) and GB.en_absorbed(surface) or 0
  local _, pollutant = PL.cloud_sprite(surface)
  local cost = PL.cost(surface, pollutant)
  local units = (cost and sp_abs > 0.05) and sp_abs / cost or 0
  local nx = GB.en_next(surface, e)

  -- banner
  local sev, head
  if peaceful then sev, head = 0, { GB.so_key(v, "so-h-peaceful") }
  elseif sp_abs > 0.05 or hour > 0 or (v.sw and nests.inside > 0) then sev, head = 2, { GB.so_key(v, "so-h-attack") }
  elseif nests.inside > 0 then sev, head = 1, { "production-plus.so-h-inside-pol" }
  elseif nests.total == 0 then sev, head = 0, { GB.so_key(v, "en-h-none") }
  else sev, head = 0, { GB.so_key(v, "en-h-quiet") } end
  local sub = { "", { "production-plus.en-s-evo", string.format("%.1f", e * 100) } }
  if nx then
    sub[#sub + 1] = "  ·  "
    sub[#sub + 1] = { "production-plus.en-s-next", EV.name(nx.name), string.format("%d", math.floor(nx.start * 100 + 0.5)) }
  end
  sub[#sub + 1] = "  ·  "
  sub[#sub + 1] = expansion and { "production-plus.so-s-expansion-on" } or { "production-plus.so-s-expansion-off" }
  local col = sev == 2 and GB.STATE.bad or (sev == 1 and GB.STATE.warn or GB.STATE.ok)
  v.el.head.caption = head
  v.el.head.style.font_color = col
  v.el.headsub.caption = sub
  v.el.headsub.style.font_color = col
  v.el.icon.sprite = sev == 0 and pick_sprite("utility/check_mark_green", "utility/check_mark", "utility/questionmark")
    or (sev == 1 and pick_sprite("utility/warning_icon", "utility/questionmark") or pick_sprite("utility/danger_icon", "utility/warning_icon"))

  -- evolution and what drives it
  local parts, sum = {}, 0
  for _, r in ipairs(EV.ROWS) do
    parts[r.key] = EV.read(surface, r.key) or 0
    sum = sum + parts[r.key]
  end
  local rec = storage.evo and storage.evo[surface.name]
  local ring = rec and rec.one_hour
  local d_hour
  if ring then
    local n = math.floor(game.tick / TICKS_PER_SAMPLE.one_hour)
    for m = n - 300, n - 50 do if ring[m] then d_hour = e * 100 - ring[m] break end end
  end
  -- expansion (shown in the evolution panel)
  local x = storage.exp and storage.exp[player.force.name] and storage.exp[player.force.name][v.surface]
  local tick = game.tick
  local nxt
  if not expansion then nxt = { "production-plus.so-s-expansion-off" }
  elseif not (x and x.seen) then nxt = { "production-plus.expansion-waiting-short" }
  else
    local cd = EV.cooldown(e) or x.cooldown
    local left = cd and (x.seen + cd - tick)
    nxt = not left and "?" or (left > 0 and { "production-plus.expansion-in", fmt_duration(left / 60) } or { "production-plus.expansion-due" })
  end
  local bh = 0
  for i = #(x and x.bases or {}), 1, -1 do
    if tick - x.bases[i].tick <= 216000 then bh = bh + 1 else break end
  end
  local lastb = x and x.bases and x.bases[#x.bases]
  GB.put(v, "evo", v.el.evo, function(r)
    GB.caption(r, { "production-plus.evolution-heading" })
    local row = r.add { type = "flow", direction = "horizontal" }
    row.style.vertical_align = "bottom"
    row.style.horizontal_spacing = 10
    row.style.top_margin = 0
    local big = row.add { type = "label", caption = string.format("%.1f%%", e * 100), tooltip = { "production-plus.en-evo-tooltip" } }
    big.style.font = "heading-1"
    local dl = row.add { type = "label", caption = d_hour and { "production-plus.en-hour", string.format("%+.2f", d_hour) } or { "production-plus.en-hour-none" } }
    dl.style.font_color = CLR.LABEL
    local h = r.add { type = "label", caption = { "production-plus.en-drives" } }
    h.style.font_color = CLR.LABEL
    h.style.top_margin = 4
    local bt = r.add { type = "table", column_count = 3 }
    bt.style.horizontal_spacing = 8
    bt.style.vertical_spacing = 4
    local bw = math.max(60, v.LW - 16 - 16 - 110 - 60 - 16)
    for _, x in ipairs(EV.ROWS) do
      local share = sum > 0 and parts[x.key] / sum or 0
      local key = x.key == "pollution" and GB.so_key(v, "en-src-pollution") or (x.key == "kills" and GB.so_key(v, "en-src-kills") or "production-plus.evolution-time")
      local tip = { "production-plus.en-src-" .. x.key .. "-tooltip" }
      local l = bt.add { type = "label", caption = { key }, tooltip = tip }
      l.style.width = 110
      local b = bt.add { type = "progressbar", value = share, tooltip = tip }
      b.style.width = bw
      b.style.color = x.color
      local val = bt.add { type = "label", caption = string.format("%.1f%%", share * 100), tooltip = tip }
      val.style.width = 60
      val.style.horizontal_align = "right"
    end
    local eh = GB.caption(r, { "production-plus.expansion" }, { "production-plus.expansion-radar" })
    eh.style.top_margin = 8
    local t = r.add { type = "table", column_count = 2 }
    t.style.horizontal_spacing = 12
    t.style.vertical_spacing = 2
    t.style.top_margin = 2
    GB.en_kv(t, { "production-plus.expansion-next" }, nxt, nil, { "production-plus.en-exp-tooltip" })
    GB.en_kv(t, { "production-plus.expansion-party" }, (x and x.party) and { "production-plus.expansion-party-n", x.party } or { "production-plus.expansion-none-seen" })
    GB.en_kv(t, { "production-plus.expansion-bases" }, { "production-plus.expansion-bases-n", bh, x and x.total or 0 })
    local lf = GB.en_kv(t, { "production-plus.expansion-last" }, lastb and { "production-plus.expansion-ago", fmt_duration((tick - lastb.tick) / 60) } or { "production-plus.expansion-none-seen" })
    if lastb then
      r.add { type = "button", caption = { "production-plus.expansion-map" }, tags = { pp = "evo_map" }, tooltip = { "production-plus.expansion-map-tooltip" } }.style.top_margin = 6
    end
  end)

  -- nests
  local sel = st.en_sel
  local seli
  for i, b in ipairs(nests.list) do if sel and math.abs(b.x - sel[1]) < 8 and math.abs(b.y - sel[2]) < 8 then seli = i end end
  if not seli then st.en_sel = nil end
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  GB.put(v, "nests", v.el.nests, function(r)
    GB.caption(r, { GB.so_key(v, "en-nests") }, { GB.so_key(v, "so-nests-hint"), nests.total })
    if #nests.list == 0 then
      local l = r.add { type = "label", caption = { GB.so_key(v, "so-nests-none") } }
      l.style.font_color = CLR.LABEL
      return
    end
    GB.nest_rows(r, v, st, surface, player, nests, seli, true)
  end)
  GB.en_map(player, st, v, surface, nests, seli)

  -- defences and losses (the slot under evolution)
  local df = GB.en_defense(player, st, surface, nests)
  local kl = GB.en_kills(player, surface)
  GB.put(v, "exp", v.el.exp, function(r)
    GB.caption(r, { "production-plus.en-def" }, { "production-plus.en-def-hint" })
    local t = r.add { type = "table", column_count = 2 }
    t.style.horizontal_spacing = 12
    t.style.vertical_spacing = 2
    t.style.top_margin = 2
    GB.en_kv(t, { "production-plus.en-turrets" }, { "production-plus.en-turrets-n", df.turrets, df.low },
      df.low > 0 and GB.STATE.warn or nil, { "production-plus.en-turrets-tooltip" })
    GB.en_kv(t, { "production-plus.en-arty" }, df.arty > 0 and { "production-plus.en-arty-n", df.arty, df.reach, #nests.list } or { "production-plus.en-none" },
      nil, { "production-plus.en-arty-tooltip" })
    GB.en_kv(t, { "production-plus.en-walls" }, PT.int(df.walls))
    GB.en_kv(t, { "production-plus.en-weak" }, df.weak and { "production-plus.en-weak-n", df.weak, df.weak_n } or { "production-plus.en-none" },
      df.weak and GB.STATE.warn or nil, { "production-plus.en-weak-tooltip" })
    local h = r.add { type = "label", style = "caption_label", caption = { "production-plus.en-kills" } }
    h.style.top_margin = 6
    local t2 = r.add { type = "table", column_count = 2 }
    t2.style.horizontal_spacing = 12
    t2.style.vertical_spacing = 2
    t2.style.top_margin = 2
    GB.en_kv(t2, { "production-plus.en-k-units" }, { "production-plus.en-k-n", PT.int(kl.units_h), PT.int(kl.units) })
    GB.en_kv(t2, { GB.so_key(v, "en-k-nests") }, { "production-plus.en-k-n", PT.int(kl.nests_h), PT.int(kl.nests) })
    GB.en_kv(t2, { "production-plus.en-k-lost" }, { "production-plus.en-k-n", PT.int(kl.lost_h), PT.int(kl.lost) },
      kl.lost_h > 0 and CLR.COLOR_RED or nil)
    GB.en_kv(t2, { "production-plus.en-k-most" }, kl.most and { "", "[entity=" .. kl.most .. "] ", EV.name(kl.most), " ×", PT.int(kl.most_n) } or { "production-plus.en-none" })
  end)

  -- stages: one bar per spawner type, markers where each unit starts
  GB.put(v, "stages", v.el.stages, function(r)
    GB.caption(r, { "production-plus.en-stages" }, { "production-plus.en-stages-hint" })
    local LBW = 170
    local BW = math.max(120, v.MW - 16 - LBW - 8 - 16)
    for _, lane in ipairs(EV.lanes(surface)) do
      local row = r.add { type = "flow", direction = "horizontal" }
      row.style.vertical_align = "center"
      row.style.horizontal_spacing = 8
      row.style.top_margin = 6
      local lab = row.add { type = "flow", direction = "horizontal" }
      lab.style.width = LBW
      lab.style.vertical_align = "center"
      lab.style.horizontal_spacing = 4
      if lane.icon then
        local ic = lab.add { type = "sprite", sprite = pick_sprite("entity/" .. lane.icon, "utility/questionmark") }
        ic.style.size = 20
        ic.style.stretch_image_to_widget_size = true
      end
      lab.add { type = "label", caption = lane.label }
      local col = row.add { type = "flow", direction = "vertical" }
      col.style.vertical_spacing = 0
      local b = col.add { type = "progressbar", value = math.max(0, math.min(1, e)) }
      b.style.width = BW
      b.style.color = { 0.45, 0.75, 0.3 }
      -- markers: icons placed at each entry's start; ones that would overlap move right
      local mk = col.add { type = "flow", direction = "horizontal" }
      mk.style.horizontal_spacing = 0
      local cursor = 0
      for _, en in ipairs(lane.entries) do
        local px = math.floor(math.max(0, math.min(1, en.start)) * (BW - 20) + 0.5)
        if px < cursor then px = cursor end
        if px > cursor then mk.add { type = "empty-widget" }.style.width = px - cursor end
        local reached = en.start <= e + 1e-9
        local tip = { "production-plus.evolution-unit-tooltip", EV.name(en.name), string.format("%d", math.floor(en.start * 100 + 0.5)) }
        local ic = mk.add { type = "sprite", sprite = pick_sprite("entity/" .. en.name, "utility/questionmark"), tooltip = tip }
        ic.style.size = 20
        ic.style.stretch_image_to_widget_size = true
        cursor = px + 20
      end
    end
    local nl = r.add { type = "label", caption = nx and { "production-plus.evolution-next", EV.name(nx.name),
      string.format("%.0f", nx.start * 100), string.format("%.1f", (nx.start - e) * 100) } or { "production-plus.evolution-all-stages" } }
    nl.style.font_color = CLR.LABEL
    nl.style.top_margin = 8
  end)

  -- attacks
  GB.put(v, "att", v.el.att, function(r)
    GB.caption(r, { "production-plus.en-attacks" })
    local t = r.add { type = "table", column_count = 2 }
    t.style.horizontal_spacing = 12
    t.style.vertical_spacing = 2
    t.style.top_margin = 2
    GB.en_kv(t, { "production-plus.so-pressure" }, peaceful and { "production-plus.so-peaceful-short" }
      or { "production-plus.so-biters", string.format(units >= 10 and "%.0f" or "%.1f", units) },
      (not peaceful and units > 0) and CLR.COLOR_RED or nil, { "production-plus.so-pressure-tooltip" })
    GB.en_kv(t, { "production-plus.en-waves" }, tostring(hour), hour > 0 and CLR.COLOR_RED or nil)
    GB.en_kv(t, { GB.so_key(v, "en-taken") }, fmt_amount(sp_abs), sp_abs > 0.05 and CLR.COLOR_RED or nil)
    GB.en_kv(t, { "production-plus.en-inside" }, { "production-plus.pt-inside-n", nests.inside, nests.total },
      nests.inside > 0 and GB.STATE.warn or CLR.COLOR_GREEN)
    local lw = r.add { type = "flow", direction = "horizontal" }
    lw.style.vertical_align = "center"
    lw.style.horizontal_spacing = 8
    lw.style.top_margin = 2
    local l = lw.add { type = "label", caption = GB.last_wave(surface) or { "production-plus.gb-wave-none" } }
    l.style.single_line = false
    l.style.maximal_width = v.RW - 16 - 40 - 16
    if last then
      lw.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/search_icon", "utility/questionmark"),
        tooltip = { "production-plus.ph-last-tooltip" }, tags = { pp = "ph_attack", x = last.x, y = last.y, s = surface.name } }.style.size = 24
    end
  end)
end

-- Nests on the Enemy page's map: red inside the cloud, amber close to it, grey further out;
-- the picked base in yellow, with the map on it.
function GB.en_map(player, st, v, surface, nests, seli)
  local mm = v.el.map
  if not (mm and mm.valid) then return end
  local key = nests.t .. ":" .. tostring(seli) .. ":" .. tostring(st.en_cloud)
  if v.marks_k == key then return end
  v.marks_k = key
  if v.el.cloudbtn and v.el.cloudbtn.valid then v.el.cloudbtn.toggled = st.en_cloud == true end
  GB.clear_marks(st)
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  local box = { spawn.x - 64, spawn.y - 64, spawn.x + 64, spawn.y + 64 }
  local sel = seli and nests.list[seli]
  if sel then
    -- spawn and the picked base in one view
    box = { math.min(spawn.x, sel.x1) - 48, math.min(spawn.y, sel.y1) - 48, math.max(spawn.x, sel.x2) + 48, math.max(spawn.y, sel.y2) + 48 }
  else
    for i = 1, math.min(5, #nests.list) do
      local b = nests.list[i]
      box = { math.min(box[1], b.x1 - 32), math.min(box[2], b.y1 - 32), math.max(box[3], b.x2 + 32), math.max(box[4], b.y2 + 32) }
    end
  end
  -- make the box the map's shape, so what's drawn covers what's shown
  local bw, bh = box[3] - box[1], box[4] - box[2]
  local want = v.map_w / math.max(1, v.map_h)
  if bw / bh < want then
    local d = (bh * want - bw) / 2
    box[1], box[3] = box[1] - d, box[3] + d
  else
    local d = (bw / want - bh) / 2
    box[2], box[4] = box[2] - d, box[4] + d
  end
  local size = math.max(box[3] - box[1], box[4] - box[2])
  local px = size / math.max(1, v.map_w)   -- tiles per pixel of the panel's map
  if st.en_cloud then GB.draw_cloud(player, st, surface, box) end
  for i, b in ipairs(nests.list) do
    local on = i == seli
    local c = on and { 1, 0.85, 0 } or (b.r == 0 and { 0.95, 0.3, 0.28 } or ((b.r and b.r <= 3) and { 0.95, 0.75, 0.25 } or { 0.6, 0.6, 0.6 }))
    GB.mark(st, rendering.draw_circle, { color = c, radius = math.max(on and 10 * px or 8, (b.x2 - b.x1) / 2 + 6), width = on and 10 or 6, filled = false,
      target = { b.x, b.y }, surface = surface, players = { player }, render_mode = "chart" })
  end
  -- spawn: a circle; with a base picked, a line to it with the distance
  GB.mark(st, rendering.draw_circle, { color = { 1, 1, 1 }, radius = math.max(12, 9 * px), width = 8, filled = false,
    target = { spawn.x, spawn.y }, surface = surface, players = { player }, render_mode = "chart" })
  GB.mark(st, rendering.draw_circle, { color = { 1, 0.85, 0 }, radius = math.max(3, 2 * px), filled = true,
    target = { spawn.x, spawn.y }, surface = surface, players = { player }, render_mode = "chart" })
  if sel then
    local d = math.sqrt((sel.x - spawn.x) ^ 2 + (sel.y - spawn.y) ^ 2)
    GB.mark(st, rendering.draw_line, { color = { 0.3, 0.85, 0.35 }, width = 6, dash_length = 3 * px, gap_length = 2 * px,
      from = { spawn.x, spawn.y }, to = { sel.x, sel.y }, surface = surface, players = { player }, render_mode = "chart" })
    GB.mark(st, rendering.draw_text, { text = string.format("%.1f m", d), color = { 1, 1, 1 }, scale = math.max(1, 25 * px),
      scale_with_zoom = true, alignment = "center", vertical_alignment = "bottom",
      target = { (spawn.x + sel.x) / 2, (spawn.y + sel.y) / 2 - 4 * px }, surface = surface, players = { player }, render_mode = "chart" })
  end
  local sig = table.concat(box, ",")
  if v.map_box ~= sig then
    v.map_box = sig
    GB.fit(mm, box, player, v.map_w, v.map_h)
  end
end

-- Nest rows for the Pollution and Enemy pages: name, distance from spawn (m), from the cloud
-- (chunks), optionally units and how many it can send; click to pick (shown on the map).
function GB.nest_rows(r, v, st, surface, player, nests, seli, units)
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = player.force.get_spawn_position(surface) end)
  local W = v.RW - 16 - 16
  local cols = { { "en-col-spawn", 64 }, { "en-col-cloud", 72 } }
  if units then cols[#cols + 1] = { "gb-col-units", 40 }; cols[#cols + 1] = { "gb-col-send", 40 }
  else cols[#cols + 1] = { GB.so_key(v, "en-col-held"):sub(17), 64 } end
  local nw = W - 24 - 24 - 8 * (#cols + 2)
  for _, c in ipairs(cols) do nw = nw - c[2] end
  nw = math.max(70, nw)
  local hd = r.add { type = "flow", direction = "horizontal" }
  hd.style.horizontal_spacing = 8
  hd.style.left_padding = 4
  hd.add { type = "empty-widget" }.style.width = 24
  local nh = hd.add { type = "label", caption = { GB.so_key(v, "en-col-name") } }
  nh.style.width = nw
  nh.style.font_color = CLR.LABEL
  for _, c in ipairs(cols) do
    local l = hd.add { type = "label", caption = { "production-plus." .. c[1] }, tooltip = { "production-plus." .. c[1] .. "-tooltip" } }
    l.style.width = c[2]
    l.style.horizontal_align = "right"
    l.style.font_color = CLR.LABEL
  end
  for i = 1, math.min(40, #nests.list) do
    local b = nests.list[i]
    local on = i == seli
    local tg = { pp = "gb_ebase", x = b.x, y = b.y }
    local dist = math.floor(math.sqrt((b.x - spawn.x) ^ 2 + (b.y - spawn.y) ^ 2) + 0.5)
    local tip = { "", { GB.so_key(v, "so-nest-tip"), b.count, b.inside, short(b.spores or 0) }, "\n", { "production-plus.en-dir", b.dir } }
    local fr = r.add { type = "frame", style = on and "pp_cell_selected" or "pp_row", tags = tg, tooltip = tip }
    fr.style.horizontally_stretchable = true
    local row = fr.add { type = "flow", direction = "horizontal", tags = tg, tooltip = tip }
    row.style.vertical_align = "center"
    row.style.horizontal_spacing = 8
    row.add { type = "sprite", tags = tg, tooltip = tip,
      sprite = b.kind and pick_sprite("entity/" .. b.kind, "utility/questionmark") or (v.sw and GB.raft_sprite() or pick_sprite("entity/biter-spawner", "utility/questionmark")) }
    local nm = row.add { type = "label", caption = { GB.so_key(v, "en-nest-name"), b.count }, tags = tg, tooltip = tip }
    nm.style.width = nw
    local cells = { tostring(dist) .. " m",
      b.r == 0 and { "production-plus.so-in-cloud-short" } or (b.r and { "production-plus.en-ch", b.r } or { "production-plus.en-ch-far", GB.SO_NEAR }) }
    if units then cells[#cells + 1] = tostring(b.units or 0); cells[#cells + 1] = "≈ " .. (b.send or 0)
    else cells[#cells + 1] = short(b.spores or 0) end
    local labels = { nm }
    for k, c in ipairs(cells) do
      local l = row.add { type = "label", caption = c, tags = tg, tooltip = tip }
      l.style.width = cols[k][2]
      l.style.horizontal_align = "right"
      labels[#labels + 1] = l
      if k == 2 and not on then l.style.font_color = b.r == 0 and CLR.COLOR_RED or ((b.r and b.r <= 3) and GB.STATE.warn or CLR.WHITE) end
      if k == 4 and not on and (b.send or 0) >= 10 then l.style.font_color = GB.STATE.bad end
      if k == 3 and not units and not on and (b.spores or 0) > 0 then l.style.font_color = CLR.COLOR_RED end
    end
    if on then for _, l in ipairs(labels) do l.style.font_color = CLR.SELECTED_TEXT end end
    row.add { type = "sprite-button", style = "tool_button", sprite = pick_sprite("utility/map", "utility/center", "utility/search_icon"),
      tags = { pp = "gb_go", x = b.x, y = b.y, s = surface.name }, tooltip = { "production-plus.gb-go-tooltip" } }.style.size = 24
  end
end

-- Right column of the Pollution and Enemy pages: the map on top (as big as fits), the nest
-- list under it, and a short box at the bottom (where it goes / attacks).
function GB.right_column(v, st, surface, rc, RW, H, nests_name, low_name)
  -- shares of the column, so the map stays the biggest part at any window size
  local low = math.max(120, math.floor(H * 0.24))
  local nh = math.max(140, math.floor(H * 0.3))
  local maph = H - 16 - nh - low
  v.el.map = GB.map_frame(rc, surface.index, RW, maph)
  v.map_w, v.map_h = RW - 4, maph - 4
  GB.map_tools(v, st, surface)
  v.el.nests = GB.region(rc, nests_name, RW, nh, true)
  v.el.low = GB.region(rc, low_name, RW, low, true)
end

-- Buttons over a page's map: the cloud on/off, zoom, pan, and back to the fitted view.
function GB.map_tools(v, st, surface)
  local mm = v.el.map
  pcall(function()
    local over = mm.add { type = "flow", direction = "horizontal" }
    over.style.width = v.map_w
    over.style.horizontal_align = "right"
    over.style.padding = { 4, 6, 0, 0 }
    local box = over.add { type = "frame", style = "slot_window_frame", direction = "horizontal" }
    local row = box.add { type = "flow", direction = "horizontal" }
    row.style.horizontal_spacing = 2
    local b = row.add { type = "sprite-button", style = "tool_button", sprite = (PL.cloud_sprite(surface)), tags = { pp = "gb_cloud" },
      tooltip = { GB.so_key(v, "en-cloud-tooltip") }, toggled = st.en_cloud == true }
    b.style.size = 28
    v.el.cloudbtn = b
    local function btn(caption, tags, tip)
      local x = row.add { type = "button", style = "tool_button", caption = caption, tags = tags, tooltip = tip }
      x.style.size = 28
      x.style.padding = 0
      x.style.font = "default-bold"
      return x
    end
    btn("+", { pp = "gb_mzoom", dir = 1 }, { "production-plus.vul-zoom-in" })
    btn("−", { pp = "gb_mzoom", dir = -1 }, { "production-plus.vul-zoom-out" })
    btn("◀", { pp = "gb_mpan", dx = -1, dy = 0 }, { "production-plus.vul-pan" })
    btn("▲", { pp = "gb_mpan", dx = 0, dy = -1 }, { "production-plus.vul-pan" })
    btn("▼", { pp = "gb_mpan", dx = 0, dy = 1 }, { "production-plus.vul-pan" })
    btn("▶", { pp = "gb_mpan", dx = 1, dy = 0 }, { "production-plus.vul-pan" })
    btn({ "production-plus.vul-fit" }, { pp = "gb_mfit" }, { "production-plus.vul-fit-tooltip" }).style.width = 40
  end)
end

-- The page (Pollution or Enemy) whose map a button belongs to.
function GB.map_view(st)
  if st.pt_view and st.pt_view.spore then return st.pt_view end
  if st.evo_view and st.evo_view.en then return st.evo_view end
end

function GB.map_move(player, st, action, tags)
  local v = GB.map_view(st)
  local mm = v and v.el.map
  if not (mm and mm.valid) then return end
  if action == "gb_mzoom" then
    mm.zoom = math.max(0.02, math.min(8, mm.zoom * (tags.dir > 0 and 1.4 or 1 / 1.4)))
  elseif action == "gb_mpan" then
    local sc = player.display_scale or 1
    local tw, th = v.map_w * sc / mm.zoom, v.map_h * sc / mm.zoom
    local p = mm.position
    mm.position = { (p.x or p[1]) + tags.dx * tw / 4, (p.y or p[2]) + tags.dy * th / 4 }
  else
    v.map_box, v.marks_k = nil, nil
    if v.en then GB.en_refresh(player, st) else GB.so_refresh(player, st) end
  end
end

-- The cloud as shaded chunks over a box (only the chunks in view; at most ~3,600 looked at).
function GB.draw_cloud(player, st, surface, box)
  local cx1, cy1 = math.floor(box[1] / 32), math.floor(box[2] / 32)
  local cx2, cy2 = math.floor(box[3] / 32), math.floor(box[4] / 32)
  local step = math.max(1, math.ceil(math.sqrt((cx2 - cx1 + 1) * (cy2 - cy1 + 1) / 3600)))
  local cells, max = {}, 0
  for cx = cx1, cx2, step do
    for cy = cy1, cy2, step do
      local p = 0
      pcall(function() p = surface.get_pollution({ cx * 32 + 16, cy * 32 + 16 }) end)
      if p > 0 then cells[#cells + 1] = { cx, cy, p }; if p > max then max = p end end
    end
  end
  local spore = GB.raft_world(surface)
  for _, c in ipairs(cells) do
    local a = 0.12 + 0.38 * math.sqrt(c[3] / max)
    local col = spore and { 0.6 * a, 0.25 * a, 0.75 * a, a } or { 0.75 * a, 0.3 * a, 0.15 * a, a }
    GB.mark(st, rendering.draw_rectangle, { color = col, filled = true, left_top = { c[1] * 32, c[2] * 32 },
      right_bottom = { (c[1] + step) * 32, (c[2] + step) * 32 }, surface = surface, players = { player }, render_mode = "chart" })
  end
end

-- Enemy overlay on spore planets: egg rafts in the spore cloud (solid), and those on your map
-- outside it (dashed), grouped into bases. Kept up to date while it's open.
GB.RAFT_SPRITES = { "entity/gleba-spawner", "entity/gleba-spawner-small", "item/pentapod-egg", "entity/biter-spawner" }

function GB.raft_world(surface)
  return surface ~= nil and GB.pollutant(surface) == "spores"
end

function GB.raft_bases(player, surface)
  local force = player.force
  local list = surface.find_entities_filtered { type = "unit-spawner" }
  local pts, polluted, seen = {}, {}, {}
  local function chunk_ok(cx, cy)
    local k = cx .. "," .. cy
    if polluted[k] == nil then
      local p = 0
      pcall(function() p = surface.get_pollution({ cx * 32 + 16, cy * 32 + 16 }) end)
      polluted[k] = p > 0
      -- on your map already (charted once by a radar or you), not only what radars see right now
      local v = false
      pcall(function() v = force.is_chunk_charted(surface, { cx, cy }) end)
      seen[k] = v
    end
    return polluted[k], seen[k]
  end
  for _, e in ipairs(list) do
    if e.valid and e.force ~= force then
      local p = e.position
      local cl, vis = chunk_ok(math.floor(p.x / 32), math.floor(p.y / 32))
      if cl or vis then
        local ab, units = 0, 0
        pcall(function() ab = e.absorbed_pollution or 0 end)
        pcall(function() units = #e.units end)
        local cost = GB.unit_cost(e.prototype, GB.pollutant(surface))
        pts[#pts + 1] = { un = e.unit_number, x = p.x, y = p.y, hw = 2, hh = 2, sig = "raft", cloud = cl, ab = ab,
          units = units, send = cost and math.floor(ab / cost) or 0, name = e.name }
      end
    end
  end
  local spawn = { x = 0, y = 0 }
  pcall(function() spawn = force.get_spawn_position(surface) end)
  local bases = {}
  for _, g in ipairs(LG.near_groups(pts, PT.BASE_LINK, PT.BASE_LINK)) do
    local x1, y1, x2, y2, inside, spores, top, best = math.huge, math.huge, -math.huge, -math.huge, 0, 0, nil, -1
    local units, send, kinds = 0, 0, {}
    for _, m in ipairs(g.members) do
      units, send = units + (m.units or 0), send + (m.send or 0)
      if m.name then kinds[m.name] = (kinds[m.name] or 0) + 1 end
      x1, y1, x2, y2 = math.min(x1, m.x - 2), math.min(y1, m.y - 2), math.max(x2, m.x + 2), math.max(y2, m.y + 2)
      if m.cloud then inside = inside + 1 end
      spores = spores + m.ab
      if m.ab > best then top, best = m.un, m.ab end
    end
    local cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
    local chunks, ck = {}, {}
    for _, m in ipairs(g.members) do
      local k = math.floor(m.x / 32) .. "," .. math.floor(m.y / 32)
      if not ck[k] then ck[k] = true; chunks[#chunks + 1] = { math.floor(m.x / 32), math.floor(m.y / 32) } end
    end
    local kind, kb = nil, 0
    for k, n in pairs(kinds) do if n > kb then kind, kb = k, n end end
    bases[#bases + 1] = { units = units, send = send, kind = kind, chunks = chunks, x1 = x1, y1 = y1, x2 = x2, y2 = y2, x = cx, y = cy, count = #g.members, inside = inside,
      spores = spores, idle = inside == 0 or nil, un = top, dist = math.sqrt((cx - spawn.x) ^ 2 + (cy - spawn.y) ^ 2) }
  end
  table.sort(bases, function(a, b)
    if (a.inside > 0) ~= (b.inside > 0) then return a.inside > 0 end
    if a.inside > 0 and a.spores ~= b.spores then return a.spores > b.spores end
    return a.dist < b.dist
  end)
  return bases
end

GB.RAFT_EVERY = 600   -- ticks between egg-raft overlay updates

-- Redo the groups from the map as it is now; the selected base stays selected (by its rafts).
function GB.ov_rafts_update(player, st)
  local m = st.gr_map
  local surface = m and game.surfaces[m.surface]
  if not (m and m.raft and surface) then return end
  local groups = GB.raft_bases(player, surface)
  if #groups == 0 then return end
  local old = m.groups[m.cur]
  local sig_old, sig_new = {}, {}
  for _, g in ipairs(m.groups) do sig_old[#sig_old + 1] = table.concat({ g.count, g.inside, math.floor(g.spores), g.x1, g.y1 }, ":") end
  for _, g in ipairs(groups) do sig_new[#sig_new + 1] = table.concat({ g.count, g.inside, math.floor(g.spores), g.x1, g.y1 }, ":") end
  if table.concat(sig_old, ",") == table.concat(sig_new, ",") then return end
  local cur = 1
  if old then
    for i, g in ipairs(groups) do
      if g.un == old.un or (old.x and math.abs(g.x - old.x) < 8 and math.abs(g.y - old.y) < 8) then cur = i break end
    end
  end
  m.groups, m.cur = groups, cur
  GR.draw(player, st)
  GR.panel_build(player, st)
end

function GB.ov_rafts(player, st, surface)
  if storage.ov_wait then storage.ov_wait[player.index] = nil end
  local groups = GB.raft_bases(player, surface)
  if #groups == 0 then
    player.print { "production-plus.ov-none-rafts" }
    GR.ov_refresh(player)
    return
  end
  GR.start(player, st, {
    key = "ov|bases|" .. surface.name, kind = "box", raft = true, ov = "bases", surface = surface.name, color = { 0.75, 0.5, 1 },
    title = { "production-plus.ov-title-rafts" }, label = { "production-plus.ov-rafts" }, groups = groups,
  })
  GR.ov_refresh(player)
end

-- Clicks in these views.
function GB.click(player, st, action, tags)
  if action == "gb_sub" then
    st.gb_sub = tags.sub
    build_window(player)
    return true
  elseif action == "gb_esub" then
    st.gb_esub = tags.sub
    build_window(player)
    return true
  elseif action == "gb_hot" then
    st.gb_hot = (st.gb_hot ~= tags.i) and tags.i or nil
    GB.refresh(player, st)
    return true
  elseif action == "gb_farm" then
    st.gb_farm = (st.gb_farm ~= tags.k) and tags.k or nil
    GB.refresh(player, st)
    return true

  elseif action == "gb_ebase" then
    local cur = st.en_sel
    st.en_sel = (cur and math.abs(cur[1] - tags.x) < 1 and math.abs(cur[2] - tags.y) < 1) and nil or { tags.x, tags.y }
    if st.pt_view and st.pt_view.spore then GB.so_refresh(player, st) else GB.en_refresh(player, st) end
    return true
  elseif action == "gb_mzoom" or action == "gb_mpan" or action == "gb_mfit" then
    GB.map_move(player, st, action, tags)
    return true
  elseif action == "gb_cloud" then
    st.en_cloud = not st.en_cloud or nil
    if st.pt_view and st.pt_view.spore then GB.so_refresh(player, st) else GB.en_refresh(player, st) end
    return true
  elseif action == "gb_raft" then
    st.gb_raft = (st.gb_raft ~= tags.un) and tags.un or nil
    GB.enemy_refresh(player, st, true)
    return true
  elseif action == "gb_go" then
    local s = tags.s or (st.gb_view and st.gb_view.surface) or (st.evo_view and st.evo_view.surface)
    LG.go(player, tags.x, tags.y, s)
    return true
  end
  return false
end

---------------------------------------------------------------------------
-- Window
---------------------------------------------------------------------------

build_window = function(player)
  local st = get_state(player.index)
  if not KIND.in_view(st.view, st.kind, resolve_surface(player, st) or player.surface) then st.kind = "items" end
  TG.resize(player)
  -- each tab keeps its own time scale (shared by the Columns and Table views)
  st.scales = type(st.scales) == "table" and st.scales or {}
  local sk = st.scales[st.kind]
  if not (sk and SCALE_BY_KEY[sk]) then sk = "one_minute" end   -- a tab not opened yet starts at the default
  -- Spoilage and Agriculture are sampled every few seconds: 10 minutes is their shortest scale
  if GB.is(st.kind) and (sk == "five_seconds" or sk == "one_minute") then sk = "ten_minutes" end
  st.scale = sk
  st.scales[st.kind] = sk
  if storage.lg_watch then storage.lg_watch[player.index] = nil end
  st.lg_view = nil
  st.gb_view = nil
  GB.clear_marks(st)
  local old = player.gui.screen[WINDOW]
  local location = old and old.valid and old.location
  if old and old.valid then old.destroy() end
  clear_graphs(st)
  st.views = {}
  st.power_view = nil
  st.raw_list, st.raw_map = nil, nil
  st.hover = nil
  st.evo_view, st.pl_sum, st.pt_view = nil, nil, nil

  local frame = player.gui.screen.add { type = "frame", name = WINDOW, direction = "vertical" }
  if location then
    -- keep the whole window on screen (it may just have grown with UI Tweaks)
    pcall(function()
      local res, sc = player.display_resolution, player.display_scale or 1
      local ow, oh = (TG.TABLE_W + TG.CHROME_W) * sc, (TG.TABLE_H + TG.CHROME_H) * sc
      local x, y = location.x or location[1], location.y or location[2]
      x = math.max(0, math.min(x, math.floor(res.width - ow)))
      y = math.max(0, math.min(y, math.floor(res.height - oh)))
      location = { x = x, y = y }
    end)
    frame.location = location
  else frame.auto_center = true end

  -- Title bar: [Columns] ==== title ==== [Table] [x]
  local bar = frame.add { type = "flow", direction = "horizontal" }
  bar.drag_target = frame
  bar.style.horizontal_spacing = 8
  bar.style.vertical_align = "center"
  toggle_button(bar, { "production-plus.columns" }, { pp = "view", view = "columns" },
    st.view == "columns", { "production-plus.columns-tooltip" })
  local d1 = bar.add { type = "empty-widget", style = "draggable_space_header" }
  d1.style.horizontally_stretchable = true
  d1.style.height = 24
  d1.drag_target = frame
  local surface = resolve_surface(player, st)
  if not surface and KIND.per_surface(st.kind) then surface = player.surface end
  local where = surface and surface_caption(surface) or { "production-plus.universe" }
  local tkey = (st.kind == "pollution" or st.kind == "evolution" or st.kind == "logistics" or GB.is(st.kind)) and ("production-plus.title-" .. st.kind) or "production-plus.title"
  local tcap = { tkey, where }
  if st.kind == "pollution" and GB.pollutant(surface or player.surface) ~= "pollution" and GB.pollutant(surface or player.surface) then
    tcap = { "production-plus.title-pollutant", where, GB.pol_caption(surface or player.surface) }
  end
  local title = bar.add { type = "label", caption = tcap, style = "frame_title" }
  title.drag_target = frame
  local d2 = bar.add { type = "empty-widget", style = "draggable_space_header" }
  d2.style.horizontally_stretchable = true
  d2.style.height = 24
  d2.drag_target = frame
  toggle_button(bar, { "production-plus.table" }, { pp = "view", view = "table" },
    st.view == "table", { "production-plus.table-tooltip" })
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "close" } }

  -- Time scales + controls on one row
  local row = frame.add { type = "flow", direction = "horizontal" }
  row.style.vertical_align = "center"
  row.style.horizontal_spacing = 4
  row.style.top_margin = 4
  local power = st.kind == "power"
  local evo = st.kind == "evolution"
  local slow = evo or GB.is(st.kind)   -- no 5 s / 1 m scales
  local gk = graph_key(st)
  -- narrower than standard (UI Tweaks): the time buttons, search and planet list narrow with
  -- the window, so this row never holds it wider than its content
  local kw = math.min(1, TG.TABLE_W / TG.BASE_W)
  for _, s in ipairs(SCALES) do
    local on = st.scale == s.key
    if slow and gk == "ten_minutes" and st.scale ~= "ten_minutes" then on = s.key == "ten_minutes" end
    local b = toggle_button(row, s.label, { pp = "scale", scale = s.key }, on)
    b.style.width = math.floor(96 * kw)
    b.enabled = not (slow and (s.key == "five_seconds" or s.key == "one_minute"))
  end
  local logi = st.kind == "logistics"
  local gbt = GB.is(st.kind) and st.view == "table"
  power = power or evo or logi or gbt   -- the controls below don't apply to Power, Evolution, Logistics or these Table views
  local push = row.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  -- search
  local search = row.add { type = "textfield", name = "pp_search", text = st.search or "", tags = { pp = "search" },
    tooltip = { "production-plus.search-tooltip" } }
  search.style.width = math.floor(200 * kw)
  search.enabled = not power
  local clear = row.add { type = "sprite-button", style = "tool_button", sprite = "utility/close",
    tooltip = { "production-plus.search-clear-tooltip" }, tags = { pp = "search_clear" } }
  clear.enabled = not power
  local csv = row.add { type = "button", caption = { "production-plus.csv" }, tooltip = { "production-plus.csv-tooltip" }, tags = { pp = "csv" } }
  csv.style.minimal_width = 0
  csv.enabled = not evo and not logi and not GB.is(st.kind)
  local ptab = st.kind == "pollution" and st.view == "table"   -- shows both shares and rates already
  local pb = toggle_button(row, "%", { pp = "mode", mode = "percent" }, st.mode == "percent" and not power and not ptab, { "production-plus.percent-tooltip" })
  pb.enabled = not power and not ptab
  local nb = toggle_button(row, "#", { pp = "mode", mode = "number" }, st.mode == "number" and not power and not ptab, { "production-plus.number-tooltip" })
  nb.enabled = not power and not ptab
  local list = listed_surfaces(player)
  local items, names, selected = { { "production-plus.universe" } }, { UNIVERSE }, 1
  -- planets first, then a "Ships" divider (not pickable) and the space platforms by name
  local planets, ships = {}, {}
  for _, s in ipairs(list) do
    if s.platform then ships[#ships + 1] = s else planets[#planets + 1] = s end
  end
  table.sort(ships, function(a, b)
    local na = a.platform and a.platform.name or a.name
    local nb2 = b.platform and b.platform.name or b.name
    return tostring(na):lower() < tostring(nb2):lower()
  end)
  local function add(s)
    items[#items + 1] = surface_caption(s)
    names[#names + 1] = s.name
    if surface and s == surface then selected = #items end
  end
  for _, s in ipairs(planets) do add(s) end
  if #ships > 0 then
    items[#items + 1] = { "production-plus.surface-ships" }
    names[#names + 1] = false
  end
  for _, s in ipairs(ships) do add(s) end
  st.surface_names = names
  local sdd = row.add { type = "drop-down", items = items, selected_index = selected, tags = { pp = "surface" } }
  if kw < 1 then sdd.style.width = math.floor(160 * kw) end
  if window_mode(player) ~= "plus-only" then
    row.add { type = "button", caption = { "production-plus.vanilla-view" }, tooltip = { "production-plus.vanilla-view-tooltip" }, tags = { pp = "vanilla" } }
  end
  local gear = row.add { type = "sprite-button", style = "button", sprite = "pp-gear", tags = { pp = "settings" },
    tooltip = { "production-plus.settings-tooltip" } }
  gear.toggled = st.settings_open == true
  gear.style.width = 32
  gear.style.height = 28
  gear.style.padding = 2
  st.gear = gear

  -- Items / Fluids as real tabs
  local tp = frame.add { type = "tabbed-pane", name = "pp_tabs", tags = { pp = "kind" } }
  tp.style.top_margin = 8
  local body
  local sel_index = 1
  for i, k in ipairs(KIND.tabs(st.view, surface or player.surface)) do
    local tab = tp.add { type = "tab", caption = k == "pollution" and GB.pol_caption(surface or player.surface) or { "production-plus." .. k } }
    local content
    if st.kind == k then
      content = tp.add { type = "flow", name = "pp_body", direction = "vertical" }
      body = content
      sel_index = i
    else
      content = tp.add { type = "empty-widget", name = "pp_empty_" .. k }
    end
    tp.add_tab(tab, content)
  end
  tp.selected_tab_index = sel_index

  local pol_off = st.kind == "pollution" and not PL.relevant(resolve_surface(player, st) or player.surface)
  if pol_off then
    PL.build_off(body)
  elseif st.kind == "power" then
    build_power(body, player, st)
  elseif evo then
    EV.build(body, player, st)
  elseif logi then
    LG.build(body, player, st)
  elseif gbt then
    GB.build(body, player, st)
  elseif ptab then
    PT.build(body, player, st)
  elseif st.view == "columns" then
    local panels = body.add { type = "flow", name = "pp_panels", direction = "horizontal" }
    panels.style.horizontal_spacing = 12
    local pol = st.kind == "pollution"
    local t1, t2, t3 = { pol and "production-plus.emitted" or "production-plus.production" },
      { pol and "production-plus.absorbed" or "production-plus.consumption" }, { pol and "production-plus.net-pol-title" or "production-plus.net" }
    if GB.is(st.kind) then t1, t2, t3 = GB.titles(st.kind) end
    build_panel(panels, player, st, "production", 1, t1)
    build_panel(panels, player, st, "consumption", 2, t2)
    build_panel(panels, player, st, "net", 3, t3)
    if st.kind == "spoilage" then
      for slot = 2, 3 do if st.graphs[slot] then st.graphs[slot].unit = "%" end end
    end
  else
    build_table(body, player, st)
  end

  queue_translations(player)
  st.pl_off = pol_off or nil
  if pol_off then -- nothing to read or scan on this planet
  elseif st.kind == "power" then power_refresh(player, st)
  elseif evo then EV.refresh(player, st)
  elseif logi then LG.refresh(player, st)
  elseif gbt then -- built and filled by GB.build
  else refresh(player, true) end
  -- a refresh can build the window again (the Power tab picking the network it was opened
  -- for, say): that build finished everything, this one stops here
  if not frame.valid or player.gui.screen[WINDOW] ~= frame then return end
  graph_tick(player, st, "open")
  storage.open[player.index] = true
  player.opened = frame
  if st.settings_open then
    build_settings(player, st)
    -- the window was just made again, on top: bring the kept settings window back in front
    local sw = player.gui.screen.pp_settings
    if sw and sw.valid then pcall(function() sw.bring_to_front() end) end
  end
end

local function close_window(player)
  GB.clear_marks(get_state(player.index))
  local frame = player.gui.screen[WINDOW]
  if frame and frame.valid then frame.destroy() end
  local sw = player.gui.screen.pp_settings
  if sw and sw.valid then sw.destroy() end
  local st = get_state(player.index)
  st.settings_open = nil
  clear_graphs(st)
  st.views = {}
  st.power_view = nil
  st.pt_view = nil
  st.lg_view = nil
  st.gb_view = nil
  GB.clear_marks(st)
  if storage.lg_watch then storage.lg_watch[player.index] = nil end
  storage.open[player.index] = nil
  GB.ZL.give(player, st)   -- the game zoom back
end

---------------------------------------------------------------------------
-- Button on the vanilla window
---------------------------------------------------------------------------

local ANCHOR = "pp_anchor"

local function update_anchor(player)
  local rel = player.gui.relative
  local existing = rel[ANCHOR]
  local want = window_mode(player) ~= "plus-only"
  if want and not existing then
    local f = rel.add {
      type = "frame", name = ANCHOR, style = "frame",
      anchor = { gui = defines.relative_gui_type.production_gui, position = defines.relative_gui_position.top },
    }
    f.style.padding = 4
    f.add { type = "button", caption = { "production-plus.open-plus" }, tooltip = { "production-plus.open-plus-tooltip" }, tags = { pp = "to_plus" } }
  elseif not want and existing then
    existing.destroy()
  end
end

local function update_all_anchors()
  for _, player in pairs(game.players) do update_anchor(player) end
end

---------------------------------------------------------------------------
-- Settings strip (gear button). Floats under the control row so the window
-- never changes size. Everything here is saved per player in storage.
---------------------------------------------------------------------------

local SETTINGS = "pp_settings"
local SETTINGS_W = 480

local function destroy_settings(player)
  local f = player.gui.screen[SETTINGS]
  if f and f.valid then f.destroy() end
end

local function place_settings(player)
  local f, main = player.gui.screen[SETTINGS], player.gui.screen[WINDOW]
  if not (f and f.valid and main and main.valid) then return end
  local sc = ui_scale(player)
  -- dragged somewhere by the player: it stays there (kept on screen), not beside the window
  local st = get_state(player.index)
  local keep = st.settings_loc
  if keep then
    local res = player.display_resolution
    local x = math.max(0, math.min(keep.x, res.width - math.floor(SETTINGS_W * sc)))
    local y = math.max(0, math.min(keep.y, res.height - math.floor(200 * sc)))
    local l = f.location
    if not (l and l.x == x and l.y == y) then f.location = { x = x, y = y } end
    return
  end
  local loc = main.location or { x = 0, y = 0 }
  f.location = {
    x = loc.x + math.floor((TG.TABLE_W + 24 - 12 - SETTINGS_W) * sc),
    y = loc.y + math.floor(78 * sc),
  }
end

-- The settings' scroll pane only gets as tall as the room left below the window's top, so the
-- window never reaches the screen's bottom edge (also redone right after it is dragged).
function GR.fit_settings(player)
  local f = player.gui.screen[SETTINGS]
  if not (f and f.valid) then return end
  pcall(function()
    local res, sc = player.display_resolution, ui_scale(player)
    local top = f.location and (f.location.y or f.location[2]) or 0
    local room = math.floor((res.height - top) / sc) - 130   -- title bar, Close row, paddings, margin
    f.pp_settings_scroll.style.maximal_height = math.max(200, room)
  end)
end

local function pct_text(n) return string.format("%d%%", n) end

---------------------------------------------------------------------------
-- UI Tweaks window (like TMB's): pages on the left, the page's settings on the right,
-- loadouts / share / reset all at the bottom. Opened from the Settings window.
---------------------------------------------------------------------------

GR.TW = { NAME = "pp_tweaks", PAGES = { "window", "bar", "col", "out" }, LW = 230, W = 820 }

-- What each page resets.
GR.TW.RESET = {
  window = { win = true, gscale = true },
  bar = { size = "bar", barw = true, offs = { "bar", "wbar", "ebar" } },
  col = { size = "col", offs = { "col", "wcol", "ecol" } },
  out = { size = "out", offs = { "out" } },
}

function GR.tweaks_close(player, st)
  local f = player.gui.screen[GR.TW.NAME]
  if f and f.valid then
    local l = f.location
    if l then st.tw_loc = { x = l.x, y = l.y } end
    f.destroy()
  end
  st.tweaks_open = nil
end

function GR.tweaks_build(player, st)
  local old = player.gui.screen[GR.TW.NAME]
  local loc = st.tw_loc
  if old and old.valid then
    local l = old.location
    if l then loc = { x = l.x, y = l.y } end
    old.destroy()
  end
  st.tweaks_open = true
  local page = st.tw_page or "window"
  local f = player.gui.screen.add { type = "frame", name = GR.TW.NAME, direction = "vertical" }
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.drag_target = f
  bar.add { type = "label", style = "frame_title", caption = { "production-plus.tw-title" }, ignored_by_interaction = true }
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "tw_close" } }

  local body = f.add { type = "flow", direction = "horizontal" }
  body.style.horizontal_spacing = 8
  -- pages
  local left = body.add { type = "frame", style = "inside_deep_frame", direction = "vertical" }
  left.style.width = 200
  left.style.padding = 6
  left.style.vertically_stretchable = true
  for i, p in ipairs(GR.TW.PAGES) do
    if p == "bar" then
      local h = left.add { type = "label", caption = { "production-plus.tw-group-overlay" } }
      h.style.font_color = CLR.LABEL
      h.style.top_margin = 8
    end
    local on = p == page
    local b = left.add { type = "button", caption = { "production-plus.tw-page-" .. p }, tags = { pp = "tw_page", page = p },
      style = on and "yellow_slot_button" or "list_box_item", tooltip = { "production-plus.tw-page-" .. p .. "-tooltip" } }
    pcall(function()
      b.style.horizontally_stretchable = true
      b.style.horizontal_align = "left"
      b.style.height = 28
      b.style.font = "default-bold"
      if on then b.style.font_color = { 0.1, 0.1, 0.1 } end
    end)
  end
  -- the page
  local right = body.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  right.style.width = GR.TW.W - 200 - 8
  right.style.vertically_stretchable = true
  local pt = right.add { type = "label", style = "caption_label", caption = { "production-plus.tw-page-" .. page } }
  pt.style.bottom_margin = 4
  local LW = GR.TW.LW
  local function heading(key)
    local l = right.add { type = "label", caption = { "production-plus.tw-h-" .. key } }
    l.style.font = "default-bold"
    l.style.font_color = { 1, 0.85, 0.4 }
    l.style.top_margin = 6
  end
  local function row(parent, key, text, tminus, tplus, can_minus, can_plus, indent)
    local r = parent.add { type = "flow", direction = "horizontal" }
    r.style.vertical_align = "center"
    r.style.horizontal_spacing = 6
    if indent then r.style.left_padding = 20 end
    local l = r.add { type = "label", caption = { "production-plus." .. key }, tooltip = { "production-plus." .. key .. "-tooltip" } }
    l.style.width = LW - (indent and 20 or 0)
    local m = r.add { type = "button", caption = "–", tags = tminus }
    m.style.width, m.style.minimal_width, m.style.padding = 32, 0, 0
    m.enabled = can_minus
    local v = r.add { type = "label", caption = text }
    v.style.width = 80
    v.style.horizontal_align = "center"
    local p = r.add { type = "button", caption = "+", tags = tplus }
    p.style.width, p.style.minimal_width, p.style.padding = 32, 0, 0
    p.enabled = can_plus
  end
  -- a collapsible position: horizontal and vertical offset rows
  local function position(which, key)
    st.tw_sec = st.tw_sec or {}
    local open = st.tw_sec[which] ~= false
    local h = right.add { type = "flow", direction = "horizontal" }
    h.style.vertical_align = "center"
    h.style.top_margin = 2
    h.style.left_padding = 6
    local b = h.add { type = "button", caption = open and "▼" or "▶", tags = { pp = "tw_sec", which = which } }
    b.style.width, b.style.height, b.style.minimal_width, b.style.padding = 22, 22, 0, 0
    local l = h.add { type = "label", caption = { "production-plus." .. key }, tags = { pp = "tw_sec", which = which },
      tooltip = { "production-plus." .. key .. "-tooltip" } }
    l.style.font = "default-bold"
    if not open then return end
    local N = GR.OV.NUDGE
    local dx, dy = GR.ov_offset(player, which)
    row(right, "tw-dx", dx .. " px", { pp = "ov_nudge", which = which, dx = -1 }, { pp = "ov_nudge", which = which, dx = 1 }, dx > -N.MAX_X, dx < N.MAX_X, true)
    row(right, "tw-dy", dy .. " px", { pp = "ov_nudge", which = which, dy = -1 }, { pp = "ov_nudge", which = which, dy = 1 }, dy > -N.MAX_Y, dy < N.MAX_Y, true)
  end
  local function size(which)
    local v = GR.ov_size(player, which)
    row(right, "tun-size", v .. " px", { pp = "ov_size", which = which, dir = -1 }, { pp = "ov_size", which = which, dir = 1 },
      v > GR.OV.SIZE.MIN, v < GR.OV.SIZE.MAX)
  end
  local shown = not GR.ov_hidden(player)
  local col_on = GR.ov_column(player)
  if page == "window" then
    heading("size")
    local mw, mh = TG.max_pct(player)
    for _, d in ipairs({ { "w", "pp-win-w", TG.SIZE.MIN_W, mw }, { "h", "pp-win-h", TG.SIZE.MIN_H, mh } }) do
      local v = TG.pct(player, d[2])
      row(right, "tun-win-" .. d[1], v .. "%", { pp = "win_size", k = d[1], dir = -1 }, { pp = "win_size", k = d[1], dir = 1 }, v > d[3], v < d[4])
    end
    heading("graphs")
    local cur = graph_scale(player, st)
    row(right, "graph-scale", cur .. "%", { pp = "gscale_step", dir = -1 }, { pp = "gscale_step", dir = 1 }, cur > GS.MIN, cur < GS.MAX)
  else
    local note
    if not shown then note = "production-plus.tw-note-hidden"
    elseif page == "bar" and col_on then note = "production-plus.tw-note-bar-col" end
    if note then
      local l = right.add { type = "label", caption = { note } }
      l.style.font_color = GB.STATE.warn
      l.style.single_line = false
      l.style.maximal_width = GR.TW.W - 240
    end
    heading("size")
    size(page)
    if page == "bar" then
      local bw = GR.ov_barw(player)
      row(right, "tun-barw", string.format("%+d px", bw), { pp = "ov_barw", dir = -1 }, { pp = "ov_barw", dir = 1 }, bw > GR.OV.BARW.MIN, bw < GR.OV.BARW.MAX)
    end
    heading("position")
    position(page, "tw-pos-panel")
    if page == "bar" then position("wbar", "tw-pos-box"); position("ebar", "tw-pos-exp")
    elseif page == "col" then position("wcol", "tw-pos-box"); position("ecol", "tw-pos-exp") end
  end
  local hint = right.add { type = "label", caption = { "production-plus.tw-hint" } }
  hint.style.font_color = CLR.LABEL
  hint.style.top_margin = 10
  local rp = right.add { type = "button", caption = { "production-plus.tw-reset-page" }, tags = { pp = "tw_reset_page", page = page } }
  rp.style.top_margin = 6

  -- loadouts, share, reset all
  local low = f.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  low.style.horizontally_stretchable = true
  low.style.top_margin = 8
  local lh = low.add { type = "label", style = "caption_label", caption = { "production-plus.tun-loadouts" } }
  local cur = GR.tun_current(player, graph_scale(player, st))
  local function slots(cap, tip, act, ask)
    local r = low.add { type = "flow", direction = "horizontal" }
    r.style.vertical_align = "center"
    r.style.horizontal_spacing = 4
    local l = r.add { type = "label", caption = { cap }, tooltip = { tip } }
    l.style.width = 120
    if ask then
      local q = r.add { type = "label", caption = { "production-plus.tun-save-ask", st.tun_save_ask } }
      q.style.font = "default-bold"
      local yes = r.add { type = "button", style = "confirm_button", caption = { "production-plus.tun-save-yes" }, tags = { pp = "ui_save", i = st.tun_save_ask, sure = true } }
      yes.style.minimal_width = 0
      local no = r.add { type = "button", caption = { "production-plus.tun-reset-no" }, tags = { pp = "ui_save_cancel" } }
      no.style.minimal_width = 0
      return
    end
    for i = 1, GR.LOADOUTS do
      local lo = GR.tun_get(player, i)
      local on = act == "ui_load" and lo and GR.tun_same(cur, lo)
      local b = r.add { type = "button", style = on and "yellow_slot_button" or "slot_button", caption = tostring(i), tags = { pp = act, i = i },
        tooltip = act == "ui_load" and (lo and { "", { "production-plus.tun-load-n", i }, "\n", GR.tun_desc(lo) } or { "production-plus.tun-load-empty", i })
          or { "production-plus.tun-save-n", i } }
      b.style.size = 32
      b.style.padding = 0
      if act == "ui_load" then b.enabled = lo ~= nil end
    end
  end
  slots("tun-load", "tun-load-tooltip", "ui_load")
  slots("tun-save", "tun-save-tooltip", "ui_save", st.tun_save_ask)
  local line = low.add { type = "line", direction = "horizontal" }
  line.style.top_margin = 6
  local sh = low.add { type = "label", style = "caption_label", caption = { "production-plus.tw-share" }, tooltip = { "production-plus.tw-share-tooltip" } }
  local sr = low.add { type = "flow", direction = "horizontal" }
  sr.style.vertical_align = "center"
  sr.style.horizontal_spacing = 6
  sr.add { type = "button", caption = { "production-plus.tw-export" }, tags = { pp = "tw_export" }, tooltip = { "production-plus.tw-export-tooltip" } }
  sr.add { type = "button", caption = { "production-plus.tw-import" }, tags = { pp = "tw_import" }, tooltip = { "production-plus.tw-import-tooltip" } }
  sr.add { type = "checkbox", state = st.tw_mods == true, caption = { "production-plus.tw-mods" }, tags = { pp = "tw_mods" },
    tooltip = { "production-plus.tw-mods-tooltip" } }
  local tf = sr.add { type = "textfield", name = "pp_tw_string", text = st.tw_str or "", tooltip = { "production-plus.tw-string-tooltip" } }
  tf.style.horizontally_stretchable = true
  tf.style.minimal_width = 200
  if st.tw_msg then
    local m = low.add { type = "label", caption = st.tw_msg }
    m.style.font_color = st.tw_msg_bad and GB.STATE.bad or GB.STATE.ok
    m.style.single_line = false
    m.style.maximal_width = GR.TW.W - 40
  end
  local rr = low.add { type = "flow", direction = "horizontal" }
  rr.style.top_margin = 6
  local push = rr.add { type = "empty-widget" }
  push.style.horizontally_stretchable = true
  if st.tun_confirm then
    local q = rr.add { type = "label", caption = { "production-plus.tun-reset-ask" } }
    q.style.font = "default-bold"
    q.style.right_margin = 6
    local yes = rr.add { type = "button", style = "red_button", caption = { "production-plus.tun-reset-yes" }, tags = { pp = "ui_reset_all", sure = true } }
    yes.style.minimal_width = 0
    local no = rr.add { type = "button", caption = { "production-plus.tun-reset-no" }, tags = { pp = "ui_reset_cancel" } }
    no.style.minimal_width = 0
  else
    rr.add { type = "button", caption = { "production-plus.tun-reset-all" }, tags = { pp = "ui_reset_all" }, tooltip = { "production-plus.tun-reset-all-tooltip" } }
  end
  if st.tw_select then
    st.tw_select = nil
    pcall(function() tf.focus(); tf.select_all() end)
  end
  if loc then f.location = loc else f.auto_center = true end
end

-- Reset one page to its defaults.
function GR.tw_reset_page(player, st, page)
  local r = GR.TW.RESET[page]
  if not r then return end
  if r.win then write_setting(player, "pp-win-w", TG.DEF["pp-win-w"]); write_setting(player, "pp-win-h", TG.DEF["pp-win-h"]) end
  if r.gscale then set_graph_scale(player, st, GS.DEF) end
  if r.size then write_setting(player, GR.OV.SIZE.KEY[r.size], GR.OV.SIZE.DEF) end
  if r.barw then write_setting(player, "pp-ov-barw", 0) end
  for _, w in ipairs(r.offs or {}) do
    write_setting(player, GR.OV.OFFSET[w][1], 0)
    write_setting(player, GR.OV.OFFSET[w][2], 0)
  end
end

-- Share: every UI Tweaks value (and the mod list, if asked) as one string.
function GR.tw_export(player, st)
  local t = { v = 1, s = GR.tun_current(player, graph_scale(player, st)) }
  if st.tw_mods then t.mods = script.active_mods end
  st.tw_str = helpers.encode_string(helpers.table_to_json(t))
  st.tw_msg, st.tw_msg_bad, st.tw_select = { "production-plus.tw-exported" }, nil, true
end

function GR.tw_import(player, st, text)
  local ok, t = pcall(function() return helpers.json_to_table(helpers.decode_string(text or "")) end)
  if not (ok and type(t) == "table" and type(t.s) == "table") then
    st.tw_msg, st.tw_msg_bad = { "production-plus.tw-import-bad" }, true
    return
  end
  for _, k in ipairs(GR.TUN_KEYS) do
    local v = tonumber(t.s[k])
    if v then
      if k == "pp-graph-scale" then set_graph_scale(player, st, math.max(GS.MIN, math.min(GS.MAX, v)))
      else write_setting(player, k, v) end
    end
  end
  st.tw_msg, st.tw_msg_bad = { "production-plus.tw-imported" }, nil
  -- their mods against yours: what differs
  if type(t.mods) == "table" then
    local diff = {}
    for name, ver in pairs(t.mods) do
      local mine = script.active_mods[name]
      if mine ~= ver then diff[#diff + 1] = name .. " " .. tostring(ver) .. (mine and (" (yours " .. mine .. ")") or " (not installed)") end
    end
    table.sort(diff)
    if #diff > 0 then
      local s = table.concat(diff, ", ", 1, math.min(#diff, 12)) .. (#diff > 12 and " …" or "")
      st.tw_msg = { "production-plus.tw-imported-mods", #diff, s }
    end
  end
end

build_settings = function(player, st)
  local main = player.gui.screen[WINDOW]
  if not (main and main.valid) then destroy_settings(player); GB.WN.close(player, st) return end
  -- the window and its scroll pane are made once; after that the contents are recorded and
  -- merged in place, so the scroll position never moves when a setting is clicked
  local f = player.gui.screen[SETTINGS]
  local real_inner
  if f and f.valid then
    local sp0 = f.pp_settings_scroll
    real_inner = sp0 and sp0.valid and sp0.children[1]
  end
  if not (real_inner and real_inner.valid and st.settings_sigs) then
    destroy_settings(player)
    f = player.gui.screen.add { type = "frame", name = SETTINGS, direction = "vertical",
      caption = { "production-plus.settings" } }
    f.style.width = SETTINGS_W
    -- the settings scroll once they'd reach past ~80% of the screen's height
    local sp = f.add { type = "scroll-pane", name = "pp_settings_scroll", vertical_scroll_policy = "auto", horizontal_scroll_policy = "never" }
    sp.style.horizontally_stretchable = true
    real_inner = sp.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
    real_inner.style.horizontally_stretchable = true
    local bottom = f.add { type = "flow", direction = "horizontal" }
    bottom.style.top_margin = 8
    local push = bottom.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    bottom.add { type = "button", caption = { "production-plus.close" }, tags = { pp = "settings" },
      tooltip = { "production-plus.settings-close-tooltip" } }
    st.settings_sigs = {}
  end
  local inner = LG.rec2({})
  local LW = 140   -- label column, the same in every group so the controls line up
  -- one group: a heading, a divider, then label / control rows
  local first = true
  local function group(key)
    if not first then
      local line = inner.add { type = "line", direction = "horizontal" }
      line.style.top_margin = 6
      line.style.bottom_margin = 2
    end
    first = false
    local hd = inner.add { type = "label", style = "caption_label", caption = { "production-plus.settings-group-" .. key } }
    hd.style.bottom_margin = 4
    local t = inner.add { type = "table", column_count = 2 }
    t.style.horizontal_spacing = 16
    t.style.vertical_spacing = 8
    t.style.left_padding = 8
    t.style.column_alignments[1] = "middle-left"
    t.style.column_alignments[2] = "middle-left"
    return t
  end
  local function name(t, key)
    local l = t.add { type = "label", caption = { "production-plus." .. key }, tooltip = { "production-plus." .. key .. "-tooltip" } }
    l.style.width = LW
  end

  -- What's New: its own window (lit until opened once on this version)
  do
    local fresh = GB.WN.unseen(st)
    local b = inner.add { type = "button", caption = { "pp-new.button", fresh and "✦ " or "", GB.WN.current() },
      tooltip = { "pp-new.button-tip" }, tags = { pp = "wn_open" }, toggled = (st.wn_open or fresh) and true or false }
    b.style.horizontally_stretchable = true
    b.style.bottom_margin = 6
  end

  -- Production window
  local t = group("window")
  name(t, "window-mode")
  local idx = 1
  for i, m in ipairs(WINDOW_MODES) do if m == window_mode(player) then idx = i end end
  local dd = t.add { type = "drop-down", selected_index = idx, tags = { pp = "wmode" },
    tooltip = { "production-plus.window-mode-tooltip" },
    items = { { "production-plus.wmode-plus" }, { "production-plus.wmode-vanilla" }, { "production-plus.wmode-plus-only" } } }
  dd.style.width = 240

  -- (Graph scale: drawn in UI Tuning)
  local function gscale_row(t)
    name(t, "graph-scale")
  local r = t.add { type = "flow", direction = "horizontal" }
  r.style.vertical_align = "center"
  r.style.horizontal_spacing = 4
  local cur = graph_scale(player, st)
  local minus = r.add { type = "button", caption = "-", tags = { pp = "gscale_step", dir = -1 },
    tooltip = { "production-plus.graph-minus-tooltip" } }
  minus.style.width = 28
  minus.enabled = cur > GS.MIN
  local l = r.add { type = "label", caption = pct_text(cur), tooltip = { "production-plus.graph-scale-tooltip" } }
  l.style.width = 52
  l.style.horizontal_align = "center"
  local plus = r.add { type = "button", caption = "+", tags = { pp = "gscale_step", dir = 1 },
    tooltip = { "production-plus.graph-plus-tooltip" } }
  plus.style.width = 28
  plus.enabled = cur < GS.MAX

  end

  -- Map overlay panel
  t = group("overlay")
  local shown = not GR.ov_hidden(player)
  name(t, "ov-show")
  local osr = t.add { type = "flow", direction = "horizontal" }
  osr.style.horizontal_spacing = 4
  for _, o in ipairs({ { v = true, key = "on" }, { v = false, key = "off" } }) do
    local b = toggle_button(osr, { "production-plus.ov-column-" .. o.key }, { pp = "ov_show", v = o.v }, shown == o.v,
      { "production-plus.ov-show-tooltip" })
    b.style.width = 56
  end
  name(t, "ov-column")
  local ocr = t.add { type = "flow", direction = "horizontal" }
  ocr.style.horizontal_spacing = 4
  local col_on = GR.ov_column(player)
  for _, o in ipairs({ { v = true, key = "on" }, { v = false, key = "off" } }) do
    local b = toggle_button(ocr, { "production-plus.ov-column-" .. o.key }, { pp = "ov_column", v = o.v }, col_on == o.v,
      { "production-plus.ov-column-tooltip" })
    b.style.width = 56
    b.enabled = shown
  end
  -- Logistics traffic (how far provider chests are traced up their belts)
  t = group("traffic")
  name(t, "belt-walk")
  local bwr = t.add { type = "flow", direction = "horizontal" }
  bwr.style.vertical_align = "center"
  bwr.style.horizontal_spacing = 4
  local bw = LG.belt_limit(player)
  local bminus = bwr.add { type = "button", caption = "-", tags = { pp = "bwalk_step", dir = -1 },
    tooltip = { "production-plus.belt-walk-minus-tooltip" } }
  bminus.style.width = 28
  bminus.enabled = bw > LG.BELT.MIN
  local bl = bwr.add { type = "label", caption = tostring(bw), tooltip = { "production-plus.belt-walk-tooltip" } }
  bl.style.width = 52
  bl.style.horizontal_align = "center"
  local bplus = bwr.add { type = "button", caption = "+", tags = { pp = "bwalk_step", dir = 1 },
    tooltip = { "production-plus.belt-walk-plus-tooltip" } }
  bplus.style.width = 28
  bplus.enabled = bw < LG.BELT.MAX

  name(t, "bw-marks")
  local mr = t.add { type = "flow", direction = "horizontal" }
  mr.style.vertical_align = "center"
  mr.style.horizontal_spacing = 8
  local nm = LG.bw_count()
  local ml = mr.add { type = "label", caption = { "production-plus.bw-marks-n", nm } }
  ml.style.width = 120
  local cb = mr.add { type = "button", caption = { "production-plus.bw-clear" }, tags = { pp = "bw_clear" },
    tooltip = { "production-plus.bw-clear-tooltip" } }
  cb.style.minimal_width = 0
  cb.style.width = 100
  cb.enabled = nm > 0

  -- UI Tweaks: its own window
  do
    local line = inner.add { type = "line", direction = "horizontal" }
    line.style.top_margin = 6
    line.style.bottom_margin = 2
    local b = inner.add { type = "button", caption = { "production-plus.tw-open" }, tags = { pp = "tw_open" },
      tooltip = { "production-plus.tw-open-tooltip" }, style = st.tweaks_open and "yellow_slot_button" or "button" }
    b.style.horizontally_stretchable = true
    b.style.height = 32
  end

  LG.merge(real_inner, inner, st.settings_sigs)
  place_settings(player)
  GR.fit_settings(player)
end

local function set_settings_open(player, st, open)
  st.settings_open = open or nil
  if st.gear and st.gear.valid then st.gear.toggled = open end
  if open then build_settings(player, st) else destroy_settings(player); GB.WN.close(player, st) end
  set_fit(player, st, open)
end

local function apply_zoom(player, st)
  local z = camera_zoom(player, st)
  for _, g in pairs(st.graphs or {}) do
    if g.cam and g.cam.valid then g.cam.zoom = z end
  end
end

script.on_event(defines.events.on_gui_location_changed, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  if el.name == WINDOW then place_settings(game.get_player(e.player_index))
  elseif el.name == SETTINGS then
    -- the player moved the settings window: remember where (saved with the player's state)
    local l = el.location
    if l then get_state(e.player_index).settings_loc = { x = l.x, y = l.y } end
    GR.fit_settings(game.get_player(e.player_index))
  end
end)

script.on_event(defines.events.on_player_display_scale_changed or defines.events.on_player_display_resolution_changed, function(e)
  place_settings(game.get_player(e.player_index))
end)

script.on_event(defines.events.on_player_created, function(e)
  update_anchor(game.get_player(e.player_index))
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(e)
  if not e.player_index then return end
  local player = game.get_player(e.player_index)
  if not player then return end
  if e.setting == "pp-window-mode" then
    update_anchor(player)
  elseif e.setting == "pp-graph-scale" then
    apply_zoom(player, get_state(e.player_index))
  end
end)

---------------------------------------------------------------------------
-- Redirect
---------------------------------------------------------------------------

script.on_event(defines.events.on_gui_opened, function(e)
  if e.gui_type == defines.gui_type.entity then
    local st = get_state(e.player_index)
    -- a click on something the traffic overlay draws goes to the overlay, not the entity
    -- under it: close the entity's window; the click is handled next tick as usual
    -- (the click may be seen before or after the window opens: without one this tick,
    -- the entity's own position stands in for it)
    local away = st.tr_map and LG.tr_away(game.get_player(e.player_index), st)
    -- opened with Shift-click: the building wins over the overlay
    if st.tr_skip == e.tick then return end
    if st.tr_map and st.tr_map.data and not away then
      local c = st.vul_click
      if not (c and c.tick == e.tick) and e.entity and e.entity.valid then
        local p = e.entity.position
        c = { tick = e.tick, x = p.x, y = p.y }
      end
      if c and LG.tr_hit(st.tr_map, c.x, c.y) then
        local player = game.get_player(e.player_index)
        if player then player.opened = nil end
        st.vul_click = st.vul_click and st.vul_click.tick == e.tick and st.vul_click or c
        storage.vul_clicks = storage.vul_clicks or {}
        storage.vul_clicks[e.player_index] = true
        return
      end
    end
    -- an electric pole opens the network window (Vanilla view in it opens the game's own)
    local ent = e.entity
    if ent and ent.valid and ent.type == "electric-pole" and st.nw_vanilla ~= e.tick then
      local player = game.get_player(e.player_index)
      if player and window_mode(player) ~= "vanilla" and PW.nw_open(player, st, ent) then return end
    end
    -- any other building or chest opens as usual, and the overlay stays on
    return
  end
  if e.gui_type ~= defines.gui_type.production then return end
  local player = game.get_player(e.player_index)
  if not player then return end
  local st = get_state(e.player_index)
  local mode = window_mode(player)

  if mode ~= "plus-only" and st.allow_vanilla then
    st.allow_vanilla = false
    return
  end
  st.allow_vanilla = false
  if mode == "vanilla" then return end

  player.opened = nil
  if st.closed_tick == game.tick then return end
  GR.land(player, st)
  build_window(player)
end)

-- Closing the window (Esc, or the game closing it): done one tick later, because opening
-- or closing the map also closes the player's open GUI. When the map was just opened or
-- closed, the window stays and is made the open GUI again (so Esc still closes it).
function GR.close_now(index)
  local st = get_state(index)
  local player = game.get_player(index)
  st.closed_tick = game.tick
  local el = player and player.gui.screen[WINDOW]
  if el and el.valid then el.destroy() end
  local sw = player and player.gui.screen.pp_settings
  if sw and sw.valid then sw.destroy() end
  st.settings_open = nil
  clear_graphs(st)
  st.views = {}
  st.power_view = nil
  storage.open[index] = nil
  if player then GB.ZL.give(player, st) end   -- the game zoom back
end

function GR.close_step()
  local q = storage.pp_close_q
  if not (q and next(q)) then return end
  for index, t in pairs(q) do
    if game.tick > t then
      q[index] = nil
      local st = get_state(index)
      local player = game.get_player(index)
      local frame = player and player.valid and player.gui.screen[WINDOW]
      if frame and frame.valid and st.ctrl_tick and math.abs(st.ctrl_tick - t) <= 1 then
        pcall(function() player.opened = frame end)
      else
        GR.close_now(index)
      end
    end
  end
end

script.on_event(defines.events.on_gui_closed, function(e)
  local el = e.element
  if el and el.valid and el.name == "pp_netwin" then
    local player = game.get_player(e.player_index)
    if player then PW.nw_close(player) end
    return
  end
  if not (el and el.valid and el.name == WINDOW) then return end
  storage.pp_close_q = storage.pp_close_q or {}
  storage.pp_close_q[e.player_index] = game.tick
end)

---------------------------------------------------------------------------
-- Input
---------------------------------------------------------------------------

local function reset_orders(st)
  for _, k in ipairs(PANELS) do st.panels[k].order = nil end
end

local on_click
-- Any "show on map" inside the Production Plus window closes the window: a click that moved
-- the map view, or started a map session (groups, territories, traffic), counts as one.
script.on_event(defines.events.on_gui_click, function(e)
  local el = e.element
  if not (el and el.valid) then return end
  local in_window = false
  local p = el
  while p do
    if p.name == WINDOW then in_window = true break end
    p = p.parent
  end
  if not in_window then return on_click(e) end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  local function where()
    local remote = player.controller_type == defines.controllers.remote
    local pos = remote and player.position
    return remote, pos and pos.x, pos and pos.y, player.surface and player.surface.name
  end
  local r0, x0, y0, s0 = where()
  local m0, v0, t0 = st.gr_map, st.vul_map, st.tr_map
  on_click(e)
  if not player.valid then return end
  local r1, x1, y1, s1 = where()
  local jumped = r1 and (not r0 or x0 ~= x1 or y0 ~= y1 or s0 ~= s1)
  local session = (st.gr_map and st.gr_map ~= m0) or (st.vul_map and st.vul_map ~= v0) or (st.tr_map and st.tr_map ~= t0)
  local frame = player.gui.screen[WINDOW]
  if (jumped or session) and frame and frame.valid then
    player.opened = nil
    close_window(player)
  end
end)

GR.on_click0 = function(e)
  local el = e.element
  if not (el and el.valid) then return end
  get_state(e.player_index).gui_click_tick = game.tick
  local tags = el.tags
  local action = tags and tags.pp
  if not action then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)

  if action:sub(1, 3) == "nw_" then return PW.nw_click(player, st, action, tags, e) end
  if action == "close" then
    player.opened = nil
    close_window(player)
  elseif action == "vanilla" then
    if window_mode(player) == "plus-only" then return end
    st.allow_vanilla = true
    player.opened = nil
    close_window(player)
    local ok = pcall(function() player.opened = defines.gui_type.production end)
    if not ok then
      st.allow_vanilla = false
      player.print { "production-plus.vanilla-failed" }
    end
  elseif action == "to_plus" then
    player.opened = nil
    build_window(player)
  elseif action == "pt_find" then
    if tags.name and tags.name ~= "" then PT.find(player, st, tags.name) end
    if st.gr_map then player.opened = nil; close_window(player) end
  elseif action == "ph_attack" then
    if tags.x then LG.go(player, tags.x, tags.y, tags.s) end
  elseif action == "pt_spawners" then
    PT.show_spawners(player, st)
    if st.gr_map then player.opened = nil; close_window(player) end
  elseif action == "pt_sort" then
    local srt = PT.sort_state(st, tags.tbl)
    if srt.col == tags.col then
      srt.asc = not srt.asc
    else
      srt.col = tags.col
      srt.asc = tags.col == "name"
    end
    build_window(player)
  elseif action == "vul_sel" then
    EV.vul_select(player, st, tags.idx)
  elseif action == "vul_map" then
    EV.vul_open_map(player, st, tags.idx)
    -- Vulcanus: the window gets out of the way once the map is open
    if st.vul_map then
      player.opened = nil
      close_window(player)
    end
  elseif action == "vul_zoom" then
    EV.map_zoom(player, st, tags.dir)
  elseif action == "vul_pan" then
    EV.map_pan(player, st, tags.dx, tags.dy)
  elseif action == "vul_fit" then
    EV.map_fit(player, st)
  elseif action == "vul_pick" then
    EV.panel_pick(player, st, tags.i)
  elseif action == "vul_step" then
    EV.panel_step(player, st, tags.dir)
  elseif action == "tr_pick" then
    LG.tr_pick(player, st, tags.i)
  elseif action and action:sub(1, 3) == "gb_" then
    GB.click(player, st, action, tags)
  elseif action == "tr_center" then
    LG.go_keep_zoom(player, tags.x, tags.y, tags.s)
  elseif action == "tr_chest_step" then
    LG.tr_step_chest(player, st, tags.d)
  elseif action == "tr_close" then
    LG.tr_finish(player, st)
  elseif action == "tr_unsel" then
    if st.tr_map then
      st.tr_map.sel = nil
      LG.tr_draw(player, st)
      LG.tr_mark_rows(st)
      LG.tr_details(player, st)
    end
  elseif action == "lg_route" then
    local surface = game.surfaces[tags.s]
    if surface then
      LG.tr_open(player, st, surface, tags.rk)
      player.opened = nil
      close_window(player)
    end
  elseif action == "lg_pick" then
    st.lg_pick = st.lg_pick or {}
    if tags.toggle then
      st.lg_open = st.lg_open or {}
      if st.lg_pick[tags.sub] == tags.key or not st.lg_open[tags.key] then st.lg_open[tags.key] = not st.lg_open[tags.key] or nil end
    end
    -- Bots and Flow: the picked item is highlighted on the items graph (Bots: again to clear)
    if tags.sub == "bots" then
      if st.lg_hl == tags.key and st.lg_pick[tags.sub] == tags.key then st.lg_hl = nil else st.lg_hl = tags.key end
    elseif tags.sub == "flow" then
      st.lg_hl = tags.key
    end
    st.lg_pick[tags.sub] = tags.key
    if (tags.sub == "bots" or tags.sub == "flow") and st.lg_sel then
      LG.set_graphs(st, st.lg_sel)
      LG.hl_apply(st)
      if st.lg_view then LG.chips(st, st.lg_view) end
      graph_tick(player, st, true)
    end
    LG.sub(player, st)
  elseif action == "lg_hl" then
    st.lg_hl = st.lg_hl ~= tags.item and tags.item or nil
    if st.lg_sel then LG.set_graphs(st, st.lg_sel) end
    LG.hl_apply(st)
    if st.lg_view then LG.chips(st, st.lg_view) end
    graph_tick(player, st, true)
    LG.sub(player, st)
  elseif action == "lg_sel" then
    if st.lg_sel ~= tags.key then st.lg_sel = tags.key; build_window(player) end
  elseif action == "lg_ren" then
    st.lg_ren = st.lg_ren ~= tags.key and tags.key or nil
    build_window(player)
  elseif action == "lg_sub" then
    if tags.key then st.lg_sel = tags.key end
    st.lg_sub = tags.sub
    build_window(player)
  elseif action == "lg_map" then
    LG.map(player, st, tags.key)
  elseif action == "lg_go" then
    LG.go(player, tags.x, tags.y, tags.s)
  elseif action == "ov" then
    GR.ov_click(player, st, tags.k)
  elseif action == "ov_page" then
    GR.ov_page_click(player, st, tags.d)
  elseif action == "ov_collapse" then
    write_setting(player, "pp-ov-collapsed", tags.v == true)
    GR.ov_build(player)
  elseif action == "tr_lock" and not LG.tr_away(player, st) then
    st.tr_lock = not st.tr_lock or nil
    if st.tr_lock then LG.tr_lock_apply(player, st) else st.tr_lim_saved = true; LG.tr_lock_release(player, st) end
    GR.ov_refresh(player)
  elseif action == "tr_tool" then
    if not LG.tr_away(player, st) then LG.bw_give(player) end
  elseif action == "tr_keep" then
    st.tr_keep = not st.tr_keep or nil
    -- turned off outside the map: nothing left to keep it on
    if not st.tr_keep and st.tr_map and player.controller_type ~= defines.controllers.remote then
      LG.tr_finish(player, st)
    else
      GR.ov_refresh(player)
    end
  elseif action == "bw_clear" then
    LG.bw_clear_all()
    build_settings(player, st)
  elseif action == "tr_world" and not LG.tr_away(player, st) then
    st.tr_world = not st.tr_world or nil
    LG.tr_follow_view(player, st)
    GR.ov_refresh(player)
  elseif action == "gr_pick" then
    GR.pick(player, st, tags.i)
  elseif action == "gr_step" then
    GR.step(player, st, tags.dir)
  elseif action == "gr_close" then
    GR.finish(player, st)
  elseif action == "gr_all" then
    -- power groups: show every group, or only the ones that matter
    local m = st.gr_map
    if m and m.power and m.ov then
      st.gr_all = not st.gr_all
      local surface = game.surfaces[m.surface]
      local pw = storage.ov_power and storage.ov_power[player.index]
      if not (pw and pw.surface == m.surface and pw.power) then pw = { power = power_state(st) } end
      local k = m.ov
      GR.finish(player, st)
      if surface then GR.ov_show(player, st, k, surface, GR.ov_power_groups(player, st, pw, surface, k)) end
    end
  elseif action == "vul_close" then
    EV.vul_end(player, st)
  elseif action == "vul_sort" then
    local vs = st.vul_sort or { col = "dist", asc = true }
    if vs.col == tags.col then vs.asc = not vs.asc else vs.col, vs.asc = tags.col, (tags.col ~= "state") end
    st.vul_sort = vs
    build_window(player)
  elseif action == "evo_map" then
    EV.show_base(player, st)
  elseif action == "gzoom" then
    KIND.zoom_click(player, st, tags.zk, tags.d, e.shift)
    graph_tick(player, st, true)
  elseif action == "gpan" then
    KIND.pan_click(player, st, tags.zk, tags.d, e.shift)
    graph_tick(player, st, true)
  elseif action == "gzreset" then
    -- let go of the lines selected on this graph
    for _, g in pairs(KIND.all_graphs(st)) do if g.xkey == tags.zk then KIND.graph_unselect(st, g); g.mark = nil; KIND.set_sel(g, KIND.gsel(st, g.panel, g.skind)) end end
    if st.gmark then st.gmark[tags.zk] = nil end
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "settings" then
    set_settings_open(player, st, not st.settings_open)
  elseif action == "pg_pick" then
    PW.pg_click(player, st, tags.what, tags.i)
  elseif action == "pg_map" then
    PW.pg_open(player, st, tags.what, tags.i)
  elseif action == "pw_tmap" then
    PW.type_map(player, st, tags.what, tags.name)
    if st.gr_map then player.opened = nil; close_window(player) end
  elseif action == "pw_line" then
    st.pw_line = st.pw_line ~= tags.name and tags.name or nil
    power_refresh(player, st)
    graph_tick(player, st, true)
  elseif action == "pw_all" then
    st.pw_all = st.pw_all or {}
    st.pw_all[tags.what] = not st.pw_all[tags.what] or nil
    power_refresh(player, st)
  elseif action == "pmin_step" then
    local step = e.shift and PW.SHOW.STEP * 10 or PW.SHOW.STEP
    -- snap to the step: 7 + 5 -> 10, 7 - 5 -> 5
    local cur = tags.bound == "max" and PW.show_max(player, tags.what) or PW.show_min(player, tags.what)
    local n = tags.dir > 0 and (math.floor(cur / step) + 1) * step or (math.ceil(cur / step) - 1) * step
    PW.set_min(player, st, tags.what, tostring(math.max(0, n)), true, tags.bound)
    GR.ov_refresh(player)
    PW.pg_sync(player, st, tags.what)
  elseif action == "ov_nudge" then
    local N = GR.OV.NUDGE
    local which = tags.which or "col"
    local dx, dy = GR.ov_offset(player, which)
    if tags.reset then dx, dy = 0, 0 else
      local step = e.control and N.FINE or (e.shift and N.BIG or N.STEP)
      dx = math.max(-N.MAX_X, math.min(N.MAX_X, dx + (tags.dx or 0) * step))
      dy = math.max(-N.MAX_Y, math.min(N.MAX_Y, dy + (tags.dy or 0) * step))
    end
    write_setting(player, GR.OV.OFFSET[which][1], dx)
    write_setting(player, GR.OV.OFFSET[which][2], dy)
    build_settings(player, st)
    local of = player.gui.screen[GR.OV.NAME]
    if of and of.valid then GR.ov_place(player, of) end
  elseif action == "ov_size" then
    local S = GR.OV.SIZE
    local step = e.shift and S.BIG or S.STEP
    local v = math.max(S.MIN, math.min(S.MAX, GR.ov_size(player, tags.which) + (tags.dir or 0) * step))
    write_setting(player, S.KEY[tags.which], v)
    build_settings(player, st)
    GR.ov_refresh(player)
  elseif action == "ov_barw" then
    local B = GR.OV.BARW
    local step = e.shift and B.BIG or B.STEP
    write_setting(player, "pp-ov-barw", math.max(B.MIN, math.min(B.MAX, GR.ov_barw(player) + (tags.dir or 0) * step)))
    build_settings(player, st)
    GR.ov_refresh(player)
  elseif action == "ui_tuning" then
    write_setting(player, "pp-ui-tuning", not (read_setting(player, "pp-ui-tuning") == true))
    build_settings(player, st)
  elseif action == "win_size" then
    local key = tags.k == "h" and "pp-win-h" or "pp-win-w"
    local mw, mh = TG.max_pct(player)
    local lo, hi = tags.k == "h" and TG.SIZE.MIN_H or TG.SIZE.MIN_W, tags.k == "h" and mh or mw
    local step = e.control and TG.SIZE.FINE or (e.shift and TG.SIZE.BIG or TG.SIZE.STEP)
    write_setting(player, key, math.max(lo, math.min(hi, TG.pct(player, key) + (tags.dir or 0) * step)))
    build_window(player)   -- same tab, view and selection; rebuilt at the new size
  elseif action == "ui_load" then
    local lo = GR.tun_get(player, tags.i)
    if lo then
      for _, k in ipairs(GR.TUN_KEYS) do
        if k ~= "pp-graph-scale" and lo[k] ~= nil then write_setting(player, k, lo[k]) end
      end
      if lo["pp-graph-scale"] then set_graph_scale(player, st, math.max(GS.MIN, math.min(GS.MAX, lo["pp-graph-scale"]))) end
      apply_zoom(player, st)
      st.tun_confirm, st.tun_save_ask = nil, nil
      GR.ov_refresh(player)
      build_window(player)
    end
  elseif action == "ui_save" then
    if GR.tun_get(player, tags.i) and not tags.sure then
      st.tun_save_ask = tags.i   -- the slot holds something: ask first
    else
      write_setting(player, "pp-ui-load-" .. tags.i, GR.tun_ser(GR.tun_current(player, graph_scale(player, st))))
      st.tun_save_ask = nil
    end
    build_settings(player, st)
  elseif action == "ui_save_cancel" then
    st.tun_save_ask = nil
    build_settings(player, st)
  elseif action == "ui_reset_cancel" then
    st.tun_confirm = nil
    build_settings(player, st)
  elseif action == "ui_reset_all" and not tags.sure then
    st.tun_confirm = true
    build_settings(player, st)
  elseif action == "ui_reset_all" then
    st.tun_confirm = nil
    for _, k in ipairs(GR.TUNING_INTS) do write_setting(player, k, 0) end
    for _, k in pairs(GR.OV.SIZE.KEY) do write_setting(player, k, GR.OV.SIZE.DEF) end
    write_setting(player, "pp-win-w", TG.DEF["pp-win-w"])
    write_setting(player, "pp-win-h", TG.DEF["pp-win-h"])
    st.settings_loc = nil   -- the settings window goes back beside the Production Plus window
    set_graph_scale(player, st, GS.DEF)
    apply_zoom(player, st)
    GR.ov_refresh(player)
    build_window(player)
  elseif action == "ov_show" then
    write_setting(player, "pp-ov-hidden", tags.v ~= true)
    if tags.v ~= true then GR.ov_end(player, st) end
    build_settings(player, st)
    if player.controller_type == defines.controllers.remote then GR.ov_build(player) end   -- builds, or removes it when hidden
  elseif action == "ov_column" then
    write_setting(player, "pp-ov-column", tags.v == true)
    build_settings(player, st)
    GR.ov_refresh(player)
  elseif action == "bwalk_step" then
    local step = e.shift and LG.BELT.STEP * 10 or LG.BELT.STEP
    local n = math.max(LG.BELT.MIN, math.min(LG.BELT.MAX, LG.belt_limit(player) + tags.dir * step))
    write_setting(player, "pp-belt-walk", n)
    build_settings(player, st)
  elseif action == "gscale_step" then
    local n = graph_scale(player, st) + tags.dir * GS.STEP
    set_graph_scale(player, st, math.max(GS.MIN, math.min(GS.MAX, n)))
    apply_zoom(player, st)
    build_settings(player, st)
  elseif action == "view" then
    st.view = tags.view
    if not KIND.in_view(st.view, st.kind) then
      st.kind = "items"
      for _, k in ipairs(PANELS) do st.panels[k].picks = nil end
    end
    build_window(player)
  elseif action == "mode" then
    st.mode = tags.mode
    build_window(player)
  elseif action == "scale" then
    st.scale = tags.scale
    st.scales = type(st.scales) == "table" and st.scales or {}
    st.scales[st.kind] = tags.scale
    build_window(player)
  elseif action == "reset" then
    st.panels[tags.panel].picks = nil
    refresh(player, true)
    graph_tick(player, st, true)
  elseif action == "pick" and e.button == defines.mouse_button_type.right then
    -- right-click: clear the picks, back to the automatic lines
    for _, k in ipairs(PANELS) do st.panels[k].picks = nil end
    st.tpick = nil
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "pick" and (e.control or e.alt) then
    local proto = KIND.proto(st.kind, (tags.key or ""):match("^(.*)|[^|]*$") or tags.key)
    if proto then pcall(function() player.open_factoriopedia_gui(proto) end) end
  elseif action == "chip" and e.button == defines.mouse_button_type.right then
    st.hidden = st.hidden or {}
    local h = st.hidden[st.kind] or {}
    st.hidden[st.kind] = h
    h[tags.key] = (not h[tags.key]) or nil
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "chip" then
    -- fit the graph to this line (and any others clicked); click again to let it go
    local s = KIND.fitsel(st, tags.panel)
    s[tags.key] = (not s[tags.key]) or nil
    if not s[tags.key] then KIND.gsel(st, tags.panel)[tags.key] = nil end
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "pick" and e.shift then
    st.pins = st.pins or {}
    local pins = st.pins[st.kind] or {}
    st.pins[st.kind] = pins
    local found = false
    for i, k in ipairs(pins) do
      if k == tags.key then table.remove(pins, i) found = true break end
    end
    if not found then pins[#pins + 1] = tags.key end
    refresh(player, true)
    graph_tick(player, st, true)
  elseif action == "pick" and st.view == "table" and not e.shift then
    -- Table view: one item at a time; its graph and details (click again: back)
    st.tpick = (st.tpick ~= tags.key) and tags.key or nil
    st.tpick_kind = st.tpick and st.kind or nil
    st.tdet = nil
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "tidle" then
    st.tidle = e.element.state or nil
    refresh(player, "sort")
  elseif action == "tfilter" then
    st.tfilter = (st.tfilter ~= tags.s) and tags.s or nil
    refresh(player, "sort")
  elseif action == "t_pedia" then
    local proto = KIND.proto(st.kind, tags.name)
    if proto then pcall(function() player.open_factoriopedia_gui(proto) end) end
  elseif action == "pick" then
    -- click: add the item's line (or take it off again); the same in all three panels
    local list = {}
    for _, k in ipairs(st.panels[tags.panel].picks or {}) do list[#list + 1] = k end
    local found
    for i, k in ipairs(list) do if k == tags.key then found = i end end
    if found then table.remove(list, found) else
      list[#list + 1] = tags.key
      while #list > KIND.MAX_PICKS do table.remove(list, 1) end
    end
    if st.hidden and st.hidden[st.kind] then st.hidden[st.kind][tags.key] = nil end
    for _, k in ipairs(PANELS) do
      local copy = {}
      for i, x in ipairs(list) do copy[i] = x end
      st.panels[k].picks = #copy > 0 and copy or nil
    end
    refresh(player, "sort")
    graph_tick(player, st, true)
  elseif action == "search_clear" then
    st.search = nil
    local f = player.gui.screen[WINDOW]
    local tf = f and f.valid and f.children[2] and f.children[2].pp_search
    if tf then tf.text = "" end
    refresh(player, true)
    graph_tick(player, st, true)
  elseif action == "csv" then
    export_csv(player, st)
  elseif action == "power_rescan" then
    start_power_scan(player, st)
    power_refresh(player, st)
  elseif action == "net_sel" then
    local ps = power_state(st)
    if ps.renaming then return end
    ps.sel = (ps.sel ~= tags.key) and tags.key or nil   -- click again to deselect
    build_window(player)                                 -- minimap / graph width depend on selection
  elseif action == "net_map" then
    show_net_on_map(player, st, tags.key)
  elseif action == "net_find" then
    show_cluster_on_map(player, st, tags.key, tags.what)
    if st.gr_map then player.opened = nil; close_window(player) end
  elseif action == "power_idle" then
    local ps = power_state(st)
    ps.show_idle = not ps.show_idle
    power_refresh(player, st)
  elseif action == "net_rename" then
    local ps = power_state(st)
    ps.renaming = (ps.renaming ~= tags.key) and tags.key or nil
    power_refresh(player, st)
  elseif action == "sort" then
    local ts = st.tsort or { col = "status", asc = true }
    if tags.col == "item" and ts.col == "item" and not ts.asc then
      ts.col, ts.asc = "status", true   -- third click on Item: back to worst first
    elseif ts.col == tags.col then
      ts.asc = not ts.asc
    else
      ts.col = tags.col
      ts.asc = (tags.col == "item" or tags.col == "net" or tags.col == "avg" or tags.col == "flow" or tags.col == "pct" or tags.col == "trend" or tags.col == "head")
    end
    st.tsort = ts
    st.panels.net.order = nil
    build_window(player)
  elseif action == "lock" then
    local p = st.panels[tags.panel]
    p.locked = not p.locked
    p.order = nil
    build_window(player)
  elseif action == "flip" then
    local p = st.panels[tags.panel]
    p.flipped = not p.flipped
    if p.locked and p.order then
      local rev = {}
      for i = #p.order, 1, -1 do rev[#rev + 1] = p.order[i] end
      p.order = rev
    end
    build_window(player)
  end
end

script.on_event(defines.events.on_gui_selected_tab_changed, function(e)
  local el = e.element
  if not (el and el.valid and el.name == "pp_tabs") then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  local kind = KIND.tabs(st.view, resolve_surface(player, st) or player.surface)[el.selected_tab_index] or "items"
  if kind ~= st.kind then
    st.kind = kind
    for _, k in ipairs(PANELS) do
      local old = st.panels[k]
      st.panels[k] = new_panel_state()
      st.panels[k].locked, st.panels[k].flipped = old.locked, old.flipped
    end
    build_window(player)
  end
end)

script.on_event(defines.events.on_gui_selection_state_changed, function(e)
  local el = e.element
  if not (el and el.valid and el.tags) then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  if el.tags.pp == "wmode" then
    local m = WINDOW_MODES[el.selected_index]
    if m and m ~= window_mode(player) then
      set_window_mode(player, st, m)
      update_anchor(player)
      if player.gui.screen[WINDOW] then build_window(player) end
    end
    return
  end
  if el.tags.pp == "tr_chest_dd" then
    LG.tr_pick_chest(player, st, el.selected_index - 1)
    return
  end
  if el.tags.pp == "surface" then
    local name = st.surface_names and st.surface_names[el.selected_index]
    if name == false then
      -- the "Ships" divider: put the drop-down back
      local cur = (st.surface == UNIVERSE and UNIVERSE) or st.surface or player.surface.name
      for i, n in ipairs(st.surface_names) do if n == cur then el.selected_index = i end end
      return
    end
    if name == UNIVERSE then
      st.surface = UNIVERSE
    elseif name == player.surface.name then
      st.surface = nil
    else
      st.surface = name
    end
    for _, k in ipairs(PANELS) do st.panels[k].picks = nil end
    reset_orders(st)
    build_window(player)
  elseif el.tags.pp == "quality" then
    local p = st.panels[el.tags.panel]
    p.quality = el.tags.values[el.selected_index] or "separate"
    p.picks = nil
    p.order = nil
    refresh(player, true)
    graph_tick(player, st, true)
  end
end)

-- Power tab: a group row's checkbox shows or hides that group on the map overlay.
script.on_event(defines.events.on_gui_checked_state_changed, function(e)
  local el = e.element
  if el and el.valid and el.tags and el.tags.pp == "tw_mods" then
    get_state(e.player_index).tw_mods = el.state
    return
  end
  if not (el and el.valid and el.tags and el.tags.pp == "pg_vis") then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  st.pg_hide = st.pg_hide or {}
  st.pg_hide[el.tags.key] = (not el.state) or nil
  local what = el.tags.what
  local v = st.power_view and st.power_view.pg and st.power_view.pg[what]
  local r = v and v.rows[el.tags.i]
  if r then
    r.idle = (not el.state) or r.idle
    PW.pg_paint(r, st.pg_gsel and st.pg_gsel[what] == r.main)
  end
  -- an open overlay of that kind follows right away
  local m = st.gr_map
  if m and m.power and m.ov == what then
    local surface = game.surfaces[m.surface]
    local pw = storage.ov_power and storage.ov_power[player.index]
    if not (pw and pw.surface == m.surface and pw.power) then pw = { power = power_state(st) } end
    GR.finish(player, st)
    if surface then GR.ov_show(player, st, what, surface, GR.ov_power_groups(player, st, pw, surface, what)) end
  end
end)

script.on_event(defines.events.on_gui_text_changed, function(e)
  local el = e.element
  if el and el.valid and el.tags and el.tags.pp == "pmin_text" then
    PW.set_min(game.get_player(e.player_index), get_state(e.player_index), el.tags.what, el.text, false, el.tags.bound)
    return
  end
  if not (el and el.valid and el.tags and el.tags.pp == "search") then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  local q = string.lower(el.text or "")
  q = q:gsub("^%s+", ""):gsub("%s+$", "")
  st.search = q ~= "" and q or nil
  refresh(player, true)
  graph_tick(player, st, true)
end)

script.on_event(defines.events.on_gui_confirmed, function(e)
  local el = e.element
  if el and el.valid and el.tags and el.tags.pp == "nw_name" then
    local player = game.get_player(e.player_index)
    local text = (el.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    PW.nw_named(player, get_state(e.player_index), text)
    return
  end
  if el and el.valid and el.tags and el.tags.pp == "pmin_text" then
    local player = game.get_player(e.player_index)
    local st = get_state(e.player_index)
    local what = el.tags.what
    PW.set_min(player, st, what, el.text, true, el.tags.bound)
    GR.ov_refresh(player)
    PW.pg_sync(player, st, what)
    return
  end
  if el and el.valid and el.tags and el.tags.pp == "lg_name" then
    local player = game.get_player(e.player_index)
    local st = get_state(e.player_index)
    local row = st.lg_view and st.lg_view.rows[el.tags.key]
    local text = (el.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if row and row.net.valid then LG.rename(row.net, el.tags.key, text ~= "" and text or nil) end
    st.lg_ren = nil
    build_window(player)
    return
  end
  if not (el and el.valid and el.tags and el.tags.pp == "net_name") then return end
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  local ps = power_state(st)
  local text = (el.text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  ps.names[el.tags.key] = text ~= "" and text or nil
  ps.renaming = nil
  power_refresh(player, st)
end)

-- Graph keys: ↑ / ↓ move a zoomed graph, + / − zoom it; they act on the graph under the mouse.
function KIND.keys_init()
for name, f in pairs({
  ["pp-graph-up"] = function(p, st, zk) KIND.pan_click(p, st, zk, 1, false) end,
  ["pp-graph-down"] = function(p, st, zk) KIND.pan_click(p, st, zk, -1, false) end,
  ["pp-graph-zoom-in"] = function(p, st, zk) KIND.mark_move(st, zk, 1) end,
  ["pp-graph-zoom-out"] = function(p, st, zk) KIND.mark_move(st, zk, -1) end,
}) do
  script.on_event(name, function(e)
    local player = game.get_player(e.player_index)
    local st = player and get_state(e.player_index)
    local zk = st and st.ghover
    if not zk then return end
    local live = false
    for _, g in pairs(KIND.all_graphs(st)) do if (g.zkey == zk or g.xkey == zk) and g.cam and g.cam.valid then live = true end end
    if not live then st.ghover = nil return end
    f(player, st, zk)
    if player.gui.screen[WINDOW] then graph_tick(player, st, true) end
  end)
end
end
KIND.keys_init()

script.on_event(defines.events.on_gui_hover, function(e)
  local el = e.element
  if el and el.valid and el.tags and el.tags.pp == "gcam" then get_state(e.player_index).ghover = el.tags.zk return end
  if el and el.valid and el.tags and el.tags.pp == "gcol" then
    local st = get_state(e.player_index)
    st.ghover = el.tags.zk
    local zk, c = el.tags.zk, el.tags.c
    KIND.xh_split(st, el)
    KIND.xh_set(game.get_player(e.player_index), st, zk, c, st.gxrow, nil)
    return
  end
  if el and el.valid and el.tags and el.tags.pp == "gband" then
    local st = get_state(e.player_index)
    local f = (el.tags.i - 0.5) / (el.tags.n or KIND.BANDS)
    st.ghover, st.gband, st.gbandf, st.gxrow = el.tags.zk, el.tags.i, f, f
    KIND.xh_set(game.get_player(e.player_index), st, el.tags.zk, el.tags.c, f, el)
    return
  end
  if el and el.valid and el.tags and el.tags.pp == "vul_mm" then get_state(e.player_index).vul_mm_hover = true return end
  if not (el and el.valid and el.tags and el.tags.pp == "pick") then return end
  apply_hover(get_state(e.player_index), el.tags.key)
end)

script.on_event(defines.events.on_gui_leave, function(e)
  local el = e.element
  if el and el.valid and el.tags and (el.tags.pp == "gcam" or el.tags.pp == "gband") then
    local st = get_state(e.player_index)
    if el.tags.pp == "gband" then
      if st.gband == el.tags.i then st.ghover, st.gband, st.gbandf = nil, nil, nil end
      KIND.xh_off(st, el.tags.zk)
    elseif st.ghover == el.tags.zk and not st.gband then
      st.ghover = nil
    end
    return
  end
  if el and el.valid and el.tags and el.tags.pp == "vul_mm" then get_state(e.player_index).vul_mm_hover = nil return end
  if not (el and el.valid and el.tags and el.tags.pp == "pick") then return end
  local st = get_state(e.player_index)
  if st.hover == el.tags.key then apply_hover(st, nil) end
end)

---------------------------------------------------------------------------
-- Live update (only while open)
---------------------------------------------------------------------------

-- /pp-perf: print how long the mod takes per tick (lists vs graphs), averaged over 5 s.
local PERF = {}   -- not saved: only used to print timings
function GB.perf_new()
  local function p() local x = helpers.create_profiler(true); return x end
  return { list = p(), graph = p(), lsum = p(), gsum = p(), n = 0 }
end
-- /pp-power-check: the raw readings behind the Power tab, to confirm the units in a real save.
commands.add_command("pp-power-check", { "production-plus.power-check-help" }, function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index)
  if not player then return end
  local st = get_state(player.index)
  local ps = st.power
  local n = ps and ps.nets and ps.nets[1]
  if ps and ps.sel then n = find_net(ps, ps.sel) or n end
  if not (n and n.net and n.net.valid) then player.print("Open the Power tab first.") return end
  local stats = n.net.statistics
  local idx = defines.flow_precision_index.five_seconds
  player.print("Network " .. tostring(n.key) .. " on " .. tostring(n.surface))
  for i = 1, math.min(3, #(n.prod_names or {})) do
    local nm = n.prod_names[i]
    local c1 = stats.get_flow_count { name = nm, category = "output", precision_index = idx, count = true }
    local c0 = stats.get_flow_count { name = nm, category = "output", precision_index = idx, count = false }
    local real, k = 0, 0
    local surface = game.surfaces[n.surface]
    for _, e in ipairs(surface and surface.find_entities_filtered { name = nm, force = player.force } or {}) do
      if e.electric_network_id and n.subs and n.subs[e.electric_network_id] then
        local ok, g = pcall(function() return e.energy_generated_last_tick end)
        if ok and g then real = real + g * 60; k = k + 1 end
      end
    end
    player.print(string.format("%s: count=true %.4g | count=false %.4g (x60 = %s) | buildings now %s (%d)",
      nm, c1, c0, si_units(c0 * 60, "W"), si_units(real, "W"), k))
  end
end)

-- Background work: what is being looked at (that job runs at its open rate, the rest trickle),
-- and one rare heavy job per tick (relists, spawner totals, surface lists) so they never pile up.
GB.W = { spoil = {}, pollution = false }
function GB.watch_update()
  local w = GB.W
  for k in pairs(w.spoil) do w.spoil[k] = nil end
  w.pollution = false
  for _, player in pairs(game.connected_players) do
    local st = storage.players and storage.players[player.index]
    if st and st.zl and not (storage.open and storage.open[player.index] and player.gui.screen[WINDOW]) then
      GB.ZL.give(player, st)   -- (the window closed some other way: give the zoom back)
    end
    if st then
      if storage.open and storage.open[player.index] then
        if st.kind == "spoilage" or st.kind == "agriculture" then
          local nm = (st.gb_view and st.gb_view.surface) or st.surface
          local s = (nm and game.surfaces[nm]) or player.surface
          if s then w.spoil[GB.key(player.force, s)] = true end
        elseif st.kind == "pollution" then
          w.pollution = true
        end
      end
      local ov = st.gr_map and st.gr_map.ov
      if ov == "pollution" or ov == "bases" then w.pollution = true end
    end
  end
end
-- Game zoom held while the Production Plus window is open (the mouse wheel zooms graphs, not the
-- world behind the window). The limits are pinned per controller and given back when the window
-- closes; not in the map while the traffic overlay holds its own map zoom limits.
GB.ZL = {}
function GB.ZL.hold(player, st)
  local ct = player.controller_type
  st.zl = st.zl or {}
  local remote = ct == defines.controllers.remote
  if remote and st.tr_map then
    if st.zl[ct] then GB.ZL.give(player, st, ct) end
    return
  end
  if st.zl[ct] then return end
  local ok, lim = pcall(function() return player.zoom_limits end)
  local z = player.zoom
  if not (ok and z) then return end
  st.zl[ct] = lim or {}
  local fix = { zoom = z }
  pcall(function() player.set_zoom_limits(ct, { closest = fix, furthest = fix, furthest_game_view = fix }) end)
end
function GB.ZL.give(player, st, ct)
  if not st.zl then return end
  for c, lim in pairs(st.zl) do
    if not ct or c == ct then
      pcall(function() player.set_zoom_limits(c, lim) end)
      st.zl[c] = nil
    end
  end
  if not next(st.zl) then st.zl = nil end
end
-- The mod itself setting the zoom (show on map): let go of the hold first; it comes back at the
-- new zoom while the window stays open.
function GB.ZL.zoom(player, z)
  local st = storage.players and storage.players[player.index]
  if st and st.zl then GB.ZL.give(player, st, player.controller_type) end
  pcall(function() player.zoom = z end)
end

GB.rare_tick = -1
function GB.rare()
  local t = game.tick
  if GB.rare_tick == t then return false end
  GB.rare_tick = t
  return true
end

-- /pp-perf also times the background work (window closed or not), per job, every 10 s.
GB.bg_prof = { secs = {}, order = {}, n = 0 }
function GB.bg_prof.run(name, fn, ...)
  local bp = GB.bg_prof
  local p = bp.secs[name]
  if not p then
    p = { tot = helpers.create_profiler(true), calls = 0 }
    bp.secs[name] = p
    bp.order[#bp.order + 1] = name
  end
  p.calls = p.calls + 1
  p.tot.restart()
  local a, b = fn(...)
  p.tot.stop()
  return a, b
end
-- the same, from inside a job, only while /pp-perf is on
function GB.prof(name, fn, ...)
  if GB.bg_prof.on then return GB.bg_prof.run(name, fn, ...) end
  return fn(...)
end
function GB.bg_prof.tick(tick)
  local bp = GB.bg_prof
  bp.n = bp.n + 1
  if (bp.slots or 0) > (bp.slots_max or 0) then bp.slots_max = bp.slots end
  bp.slots = 0
  if bp.n < 600 then return end
  -- a profiler in a message is read when the message is shown, so each report keeps its
  -- own profilers and the next 10 s get new ones
  local lines = {}
  for _, name in ipairs(bp.order) do
    local p = bp.secs[name]
    if p.calls > 0 then
      lines[#lines + 1] = { "", "PP bg 10 s  ", name, " x", p.calls, ": ", p.tot }
    end
    p.tot, p.calls = helpers.create_profiler(true), 0
  end
  lines[#lines + 1] = { "", "PP bg 10 s  spoilage slots read: most in one tick ", bp.slots_max or 0,
    ", biggest inventory ", bp.big or 0, " (", bp.big_name or "-", ")" }
  bp.slots_max, bp.big, bp.big_name = 0, 0, nil
  for _, l in ipairs(lines) do log(l) end
  for index in pairs(PERF) do
    local pl = game.get_player(index)
    if pl then for _, l in ipairs(lines) do pl.print(l) end end
  end
  bp.n = 0
end

commands.add_command("pp-perf", { "production-plus.perf-help" }, function(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index)
  if not player then return end
  if PERF[player.index] then
    PERF[player.index] = nil
    player.print { "production-plus.perf-off" }
  else
    PERF[player.index] = GB.perf_new()
    player.print { "production-plus.perf-on" }
  end
end)

script.on_event(defines.events.on_tick, function(e)
  if storage.format ~= DATA_FORMAT then migrate() end
  if storage.anchors_dirty then
    storage.anchors_dirty = nil
    update_all_anchors()
  end
  if e.tick % 30 == 0 or GB.W.dirty then GB.W.dirty = nil; GB.watch_update() end
  local bp = next(PERF) and GB.bg_prof
  GB.bg_prof.on = bp and true or nil
  if bp then
    bp.run("translate", translation_step)
    if e.tick % EV.EVERY == 0 then
      bp.run("record evo", EV.record, e.tick); bp.run("record pollution", PL.record, e.tick); bp.run("record power", PW.record, e.tick)
    end
    bp.run("pollution scan", PL.bg, e.tick)
    bp.run("demolisher sight", EV.vul_background, e.tick)
    bp.run("vulcanus map", EV.vul_map_tick, e.tick)
    bp.run("click", EV.click_tick, e.tick)
    bp.run("groups", GR.tick, e.tick)
    bp.run("overlay tick", GR.ov_tick, e.tick)
    bp.run("overlay step", GR.ov_step)
    bp.run("logistics", LG.tick, e.tick)
    bp.run("close step", GR.close_step)
    bp.run("belt changes", LG.bchg_step)
    bp.run("traffic", LG.tr_tick, e.tick)
    bp.run("spoilage", GB.tick, e.tick)
    bp.run("network window", PW.nw_tick, e.tick)
    bp.tick(e.tick)
  else
    translation_step()
    if e.tick % EV.EVERY == 0 then EV.record(e.tick); PL.record(e.tick); PW.record(e.tick) end
    PL.bg(e.tick)
    EV.vul_background(e.tick)
    EV.vul_map_tick(e.tick)
    EV.click_tick(e.tick)
    GR.tick(e.tick)
    GR.ov_tick(e.tick)
    GR.ov_step()
    LG.tick(e.tick)
    GR.close_step()
    LG.bchg_step()
    LG.tr_tick(e.tick)
    GB.tick(e.tick)
    PW.nw_tick(e.tick)
  end
  local open = storage.open
  if not (open and next(open)) then return end
  for index in pairs(open) do
    local player = game.get_player(index)
    if not (player and player.connected and player.gui.screen[WINDOW]) then
      open[index] = nil
      if player then
        local st = get_state(index)
        if player.valid then GB.ZL.give(player, st) end
        clear_graphs(st)
        st.views = {}
        st.pt_view = nil
      end
    else
      local st = get_state(index)
      TG.resize(player)
      GB.ZL.hold(player, st)
      local perf = PERF[index]
      -- stagger players so they don't all refresh on the same tick
      local t = e.tick + index
      if perf then perf.list.reset() end
      if st.kind == "logistics" then
        if t % FULL_INTERVAL == 0 and LG.refresh(player, st, true) == "rebuild" then build_window(player) end
      elseif st.kind == "evolution" then
        if t % FULL_INTERVAL == 0 then EV.refresh(player, st)
        elseif st.vul_sel and t % EV.V.SEL_EVERY == 0 then EV.vul_refresh(player, st, true) end
      elseif GB.is(st.kind) and st.view == "table" then
        if t % (FULL_INTERVAL * 2) == 0 then GB.refresh(player, st)
        elseif t % 6 == 0 and st.kind == "agriculture" then GB.gauge_tick(player, st) end
      elseif st.kind == "power" then
        local ps = power_state(st)
        if ps.scan_where and ps.scan_where ~= PW.where(st, player) then
          -- the tab now shows another planet: drop the old networks and scan this one
          ps.nets, ps.scan, ps.sel = {}, nil, nil
          start_power_scan(player, st)
        end
        if ps.scan then
          power_scan_step(st)
        elseif ps.scan_started and e.tick - ps.scan_started >= PW.SCAN_INTERVAL then
          start_power_scan(player, st)
        end
        if not ps.scan then PW.pg_step(player, st) end
        if t % PW.LIST_INTERVAL == 0 then power_refresh(player, st) end
        PW.fc_pan(st.power_view)
      else
        continue_views(st)
        if st.view == "table" and (st.kind == "items" or st.kind == "fluids") then CAP.step(player, st) end
        if st.view == "table" and st.kind == "pollution" and not st.pl_off then PS.step(player, st) end
        if t % FULL_INTERVAL == 0 then
          refresh(player, "sort")
        elseif t % LIST_INTERVAL == 0 then
          refresh(player, "hot")
        end
      end
      if perf then perf.list.stop(); perf.graph.reset() end
      graph_tick(player, st, false)
      if perf then
        perf.graph.stop()
        perf.lsum.add(perf.list)
        perf.gsum.add(perf.graph)
        perf.n = perf.n + 1
        if perf.n >= 300 then
          perf.lsum.divide(perf.n)
          perf.gsum.divide(perf.n)
          player.print { "production-plus.perf-report", perf.lsum, perf.gsum }
          log { "production-plus.perf-report", perf.lsum, perf.gsum }
          perf.lsum = helpers.create_profiler(true)
          perf.gsum = helpers.create_profiler(true)
          perf.n = 0
        end
      end
    end
  end
end)

script.on_event(defines.events.on_player_selected_area, function(e) LG.bw_select(e, "line") end)
-- a marked belt that's mined or destroyed loses its mark
-- A belt piece (or balancer block) built, rotated, flipped or removed: noted here, handled on
-- the next tick all together (a blueprint paste is one batch).
function LG.bchg_note(ent, gone)
  if not (ent and ent.valid) then return end
  if not (LG.BELT_TYPES[ent.type] or LG.is_bal(ent)) then return end
  storage.lg_bchg = storage.lg_bchg or {}
  local q = storage.lg_bchg
  local p = ent.position
  q[#q + 1] = { s = ent.surface.name, x = p.x, y = p.y, e = (not gone) and ent or nil }
end
function LG.bw_built(e) LG.bchg_note(e.entity or e.created_entity) end

-- Does belt piece ent hand items on to a marked piece (it feeds the mark, side-loads included)?
function LG.bw_feeds_mark(m, ent)
  local up = {}
  for _, n in ipairs(LG.bw_next(ent, true)) do if n.valid and n.unit_number then up[n.unit_number] = true end end
  for _, n in ipairs(LG.bw_next(ent)) do
    if n.valid and n.unit_number and not up[n.unit_number] and m[n.unit_number] then return true end
  end
  return false
end

-- A new piece joining a mark, plus the unmarked pieces behind it back to the next marked
-- piece (a re-route closing up). If the walk back never meets a mark, only the piece itself.
function LG.bw_join_path(m, ent)
  local par, list, head = { [ent.unit_number] = 0 }, { ent }, 1
  while head <= #list and #list < 2000 do
    local cur = list[head]
    head = head + 1
    for _, n in ipairs(LG.bw_next(cur, true)) do
      if n.valid and n.unit_number and par[n.unit_number] == nil and LG.BELT_TYPES[n.type] then
        if m[n.unit_number] then
          local path, at = {}, cur
          while at do
            path[#path + 1] = at
            local pu = par[at.unit_number]
            at = (pu ~= 0) and pu or nil
          end
          return path
        end
        par[n.unit_number] = cur
        list[#list + 1] = n
      end
    end
  end
  return { ent }
end

-- Distance from point (px, py) to the segment (ax, ay)-(bx, by).
function LG.seg_dist(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local l2 = dx * dx + dy * dy
  local t = l2 > 0 and math.max(0, math.min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) or 0
  local qx, qy = ax + t * dx - px, ay + t * dy - py
  return math.sqrt(qx * qx + qy * qy)
end

LG.BCHG = { NEAR = 1.6, NEAR_CHEST = 3.5, PASSES = 30 }
function LG.bchg_step()
  local q = storage.lg_bchg
  if not (q and #q > 0) then return end
  storage.lg_bchg = nil
  local by_surf = {}
  for _, c in ipairs(q) do
    by_surf[c.s] = by_surf[c.s] or {}
    table.insert(by_surf[c.s], c)
  end
  for sname, list in pairs(by_surf) do
    local surface = game.surfaces[sname]
    if surface then
      -- marks: rotated pieces re-stored, new pieces joining a marked line's flow marked
      -- (side-loads included: the game counts them as inputs), neighbours' links refreshed
      local m = storage.lg_marks and storage.lg_marks[sname]
      if m and next(m) then
        local changed = false
        local fresh = {}
        for _, c in ipairs(list) do if c.e and c.e.valid and c.e.unit_number then fresh[#fresh + 1] = c.e end end
        for _, ent in ipairs(fresh) do
          if ent.valid and LG.BELT_TYPES[ent.type] and not m[ent.unit_number] and LG.bw_feeds_mark(m, ent) then
            for _, b in ipairs(LG.bw_join_path(m, ent)) do LG.bw_store(m, b) end
            changed = true
          end
        end
        -- re-store every marked piece that changed or touches a change (direction, links)
        for _, ent in ipairs(fresh) do
          if ent.valid and m[ent.unit_number] then LG.bw_store(m, ent); changed = true end
          if ent.valid and LG.BELT_TYPES[ent.type] then
            for _, n in ipairs(LG.bw_next(ent)) do
              if n.valid and n.unit_number and m[n.unit_number] then LG.bw_store(m, n); changed = true end
            end
          end
        end
        for _, c in ipairs(list) do
          if not c.e then
            -- removed: marked pieces around it lose their link to it
            pcall(function()
              for _, n in ipairs(surface.find_entities_filtered { area = { { c.x - 1.6, c.y - 1.6 }, { c.x + 1.6, c.y + 1.6 } }, type = LG.BW.TYPES }) do
                if n.valid and n.unit_number and m[n.unit_number] then LG.bw_store(m, n); changed = true end
              end
            end)
          end
        end
        if changed then LG.bw_changed(surface) end
      end
      -- provider traces running past a change: redone right away
      local hit = false
      for _, r in pairs(storage.lg_trace or {}) do
        if (r.surf == nil or r.surf == sname) and r.t and r.t >= 0 then
          local near = false
          for _, c in ipairs(list) do
            if r.pos and math.abs(r.pos[1] - c.x) <= LG.BCHG.NEAR_CHEST and math.abs(r.pos[2] - c.y) <= LG.BCHG.NEAR_CHEST then near = true end
            if not near and r.stop and math.abs(r.stop[1] - c.x) <= LG.BCHG.NEAR and math.abs(r.stop[2] - c.y) <= LG.BCHG.NEAR then near = true end
            if not near then
              for _, l in ipairs(r.lines or {}) do
                if LG.seg_dist(c.x, c.y, l[1], l[2], l[3], l[4]) <= LG.BCHG.NEAR then near = true break end
              end
            end
            if near then break end
          end
          if near then r.t = -LG.CL.TRACE_TTL; hit = true end
        end
      end
      if hit then
        storage.lg_tq_set = {}
        for index in pairs(storage.tr_players or {}) do
          local st = get_state(index)
          if st and st.tr_map and st.tr_map.data and st.tr_map.surface == sname then st.tr_map.data.t = -LG.TR.EVERY end
        end
      end
    end
  end
end

function LG.bw_gone(e)
  local ent = e.entity
  LG.bchg_note(ent, true)
  if not (ent and ent.valid and ent.unit_number and storage.lg_marks) then return end
  local m = storage.lg_marks[ent.surface.name]
  if m and m[ent.unit_number] then
    m[ent.unit_number] = nil
    if storage.lg_mark_lines then storage.lg_mark_lines[ent.surface.name] = nil end
  end
end
function LG.bw_events()
  local belt_filter = {}
  for t in pairs(LG.BELT_TYPES) do belt_filter[#belt_filter + 1] = { filter = "type", type = t } end
  belt_filter[#belt_filter + 1] = { filter = "type", type = "simple-entity-with-force" }   -- balancer blocks
  for _, ev in ipairs({ "on_player_mined_entity", "on_robot_mined_entity", "on_entity_died", "script_raised_destroy" }) do
    if defines.events[ev] then script.on_event(defines.events[ev], LG.bw_gone, belt_filter) end
  end
  for _, ev in ipairs({ "on_built_entity", "on_robot_built_entity", "script_raised_built", "script_raised_revive", "on_space_platform_built_entity" }) do
    if defines.events[ev] then script.on_event(defines.events[ev], LG.bw_built, belt_filter) end
  end
  for _, ev in ipairs({ "on_player_rotated_entity", "on_player_flipped_entity" }) do
    if defines.events[ev] then script.on_event(defines.events[ev], function(e) LG.bchg_note(e.entity) end) end
  end
end
LG.bw_events()
script.on_event(defines.events.on_player_alt_selected_area, function(e) LG.bw_select(e, "point") end)
script.on_event(defines.events.on_player_reverse_selected_area, function(e) LG.bw_select(e, "unmark") end)
script.on_event(defines.events.on_player_alt_reverse_selected_area, function(e) LG.bw_select(e, "unmark") end)
script.on_event(defines.events.on_unit_group_finished_gathering, function(e) PL.group_set_off(e) end)
if defines.events.on_tower_mined_plant then
  script.on_event(defines.events.on_tower_mined_plant, function(e) GB.on_harvest(e) end)
end
script.on_event(defines.events.on_chunk_generated, function(e) PL.chunk_generated(e) end)
script.on_event(defines.events.on_chunk_deleted, function(e) PL.chunk_deleted(e) end)

script.on_init(function()
  init_storage()
  storage.format = DATA_FORMAT
  update_all_anchors()
end)

-- Clicks: the UI Tweaks window's own actions, then everything else; the window follows any
-- change made to what it shows.
-- What's New (like Too Many Buildables'): a button at the top of Settings, lit until the window has
-- been opened once on this version; one line per feature with a dense tooltip. Mods can't read
-- changelog.txt at runtime, so the text lives in locale/en/whatsnew.cfg ([pp-new]).
GB.WN = { NAME = "pp_whatsnew", W = 400,
  VERSIONS = {   -- newest first: the current version and the two before it
    { v = "0.4.3", items = { "eurika", "crosshair" } },
    { v = "0.4.2", items = { "centre" } },
    { v = "0.4.1", items = { "wheel" } },
  } }
function GB.WN.current() return script.active_mods["production-plus"] or GB.WN.VERSIONS[1].v end
function GB.WN.unseen(st) return st.wn_seen ~= GB.WN.current() end
function GB.WN.close(player, st)
  local f = player.gui.screen[GB.WN.NAME]
  if f and f.valid then
    local l = f.location
    if l then st.wn_loc = { x = l.x, y = l.y } end
    f.destroy()
  end
  st.wn_open = nil
end
function GB.WN.build(player, st)
  local WN = GB.WN
  local screen = player.gui.screen
  local old = screen[WN.NAME]
  local loc = st.wn_loc
  if old and old.valid then
    local l = old.location
    if l then loc = { x = l.x, y = l.y } end
    old.destroy()
  end
  if not st.wn_open then return end
  local f = screen.add { type = "frame", name = WN.NAME, direction = "vertical" }
  f.style.width = WN.W
  local bar = f.add { type = "flow", direction = "horizontal" }
  bar.drag_target = f
  bar.add { type = "label", style = "frame_title", caption = { "pp-new.title" }, ignored_by_interaction = true }
  local drag = bar.add { type = "empty-widget", style = "draggable_space_header", ignored_by_interaction = true }
  drag.style.horizontally_stretchable = true
  drag.style.height = 24
  bar.add { type = "sprite-button", style = "frame_action_button", sprite = "utility/close", tags = { pp = "wn_close" } }
  -- version tabs
  local tab = st.wn_tab or WN.VERSIONS[1].v
  local tabs = f.add { type = "flow", direction = "horizontal" }
  tabs.style.horizontal_spacing = 4
  for i, ver in ipairs(WN.VERSIONS) do
    local b = tabs.add { type = "button", caption = ver.v, toggled = ver.v == tab, tags = { pp = "wn_tab", v = ver.v },
      tooltip = i == 1 and { "pp-new.tab-current" } or nil }
    b.style.minimal_width = 72
  end
  local box = f.add { type = "frame", style = "inside_shallow_frame_with_padding", direction = "vertical" }
  box.style.horizontally_stretchable = true
  local list = box.add { type = "flow", direction = "vertical" }
  list.style.vertical_spacing = 2
  local ver
  for _, x in ipairs(WN.VERSIONS) do if x.v == tab then ver = x end end
  ver = ver or WN.VERSIONS[1]
  local k = ver.v:gsub("%.", "_")
  local function line(caption, tip)
    local r = list.add { type = "flow", direction = "horizontal", tooltip = tip }
    r.style.vertical_align = "center"
    local l = r.add { type = "label", caption = { "", "• ", caption }, tooltip = tip }
    l.style.single_line = false
    l.style.maximal_width = WN.W - 70
    local push = r.add { type = "empty-widget" }
    push.style.horizontally_stretchable = true
    r.add { type = "label", caption = "[img=utility/tip_icon]", tooltip = tip }
  end
  for _, item in ipairs(ver.items) do
    line({ "pp-new." .. k .. "-" .. item }, { "pp-new." .. k .. "-" .. item .. "-tip" })
  end
  if ver.fixes then line({ "pp-new.fixes", ver.fixes }, { "pp-new." .. k .. "-fixes-tip" }) end
  local foot = f.add { type = "label", caption = { "pp-new.foot" } }
  foot.style.font_color = { 0.6, 0.6, 0.6 }
  foot.style.single_line = false
  foot.style.maximal_width = WN.W - 24
  -- beside Settings, or where it was left
  if loc then
    f.location = loc
  else
    local s = screen[SETTINGS]
    local sc = player.display_scale
    if s and s.valid and s.location then
      local x = s.location.x + (SETTINGS_W + 8) * sc
      if x + WN.W * sc > player.display_resolution.width then x = math.max(0, s.location.x - (WN.W + 8) * sc) end
      f.location = { math.floor(x), s.location.y }
    else
      f.auto_center = true
    end
  end
end
function GB.WN.toggle(player, st)
  st.wn_open = not st.wn_open or nil
  if st.wn_open then
    st.wn_seen = GB.WN.current()
    st.wn_tab = GB.WN.VERSIONS[1].v
    GB.WN.build(player, st)
  else
    GB.WN.close(player, st)
  end
end

GR.TW.FOLLOW = { ov_nudge = true, ov_size = true, ov_barw = true, win_size = true, gscale_step = true, ui_load = true,
  ui_save = true, ui_save_cancel = true, ui_reset_all = true, ui_reset_cancel = true, ov_show = true, ov_column = true }
on_click = function(e)
  local el = e.element
  local tags = el and el.valid and el.tags
  local action = tags and tags.pp
  local player = game.get_player(e.player_index)
  local st = get_state(e.player_index)
  if action == "gband" then
    local g
    for _, x in pairs(KIND.all_graphs(st)) do if x.xkey == tags.zk and x.xh then g = x end end
    local d = g and g.xh.lsi and g.descs[g.xh.lsi]
    local done = false
    if e.button == defines.mouse_button_type.right then
      done = g and KIND.graph_unselect(st, g)
    elseif d and d.key then
      done = KIND.graph_select(st, g, d.key, g.xh.q)
    end
    if done then
      -- this graph at once (others, like the network window's, aren't redone by refresh)
      KIND.set_sel(g, KIND.gsel(st, g.panel, g.skind))
      g.pin_pi, g.pin_tq, g.xh.fresh = player.index, g.xh.tq, true
      if player.gui.screen[WINDOW] then refresh(player, "sort"); graph_tick(player, st, true) end
    else
      KIND.graph_centre(player, st, tags.zk, (tags.i - 0.5) / (tags.n or KIND.BANDS))
    end
    return
  elseif action == "wn_open" then
    GB.WN.toggle(player, st)
    build_settings(player, st)   -- the button stops glowing
    return
  elseif action == "wn_close" then
    GB.WN.close(player, st)
    build_settings(player, st)
    return
  elseif action == "wn_tab" then
    st.wn_tab = tags.v
    GB.WN.build(player, st)
    return
  elseif action == "tw_open" then
    if st.tweaks_open then GR.tweaks_close(player, st) else GR.tweaks_build(player, st) end
    build_settings(player, st)
    return
  elseif action == "tw_close" then
    GR.tweaks_close(player, st)
    build_settings(player, st)
    return
  elseif action == "tw_page" then
    st.tw_page = tags.page
    st.tw_msg = nil
    GR.tweaks_build(player, st)
    return
  elseif action == "tw_sec" then
    st.tw_sec = st.tw_sec or {}
    st.tw_sec[tags.which] = st.tw_sec[tags.which] == false
    GR.tweaks_build(player, st)
    return
  elseif action == "tw_reset_page" then
    GR.tw_reset_page(player, st, tags.page)
    GR.ov_refresh(player)
    if player.gui.screen[WINDOW] then build_window(player) end
    GR.tweaks_build(player, st)
    return
  elseif action == "tw_export" then
    GR.tw_export(player, st)
    GR.tweaks_build(player, st)
    return
  elseif action == "tw_import" then
    local f = player.gui.screen[GR.TW.NAME]
    local tf
    local function find(x) if x.name == "pp_tw_string" then tf = x return end for _, k in ipairs(x.children) do if not tf then find(k) end end end
    if f and f.valid then find(f) end
    st.tw_str = tf and tf.text or st.tw_str
    GR.tw_import(player, st, st.tw_str)
    GR.ov_refresh(player)
    if player.gui.screen[WINDOW] then build_window(player) end
    GR.tweaks_build(player, st)
    return
  end
  GR.on_click0(e)
  if st.tweaks_open and action and GR.TW.FOLLOW[action] and player and player.valid then GR.tweaks_build(player, st) end
end
