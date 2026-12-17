local function sprite(name, file, size)
  return {
    type = "sprite",
    name = name,
    filename = "__production-plus__/graphics/" .. file,
    size = size,
    flags = { "gui-icon" },
  }
end

data:extend({
  sprite("pp-lock", "lock.png", 32),
  sprite("pp-unlock", "unlock.png", 32),
  sprite("pp-flip", "flip.png", 32),
  sprite("pp-white", "white.png", 8),
  sprite("pp-sort-asc", "sort-asc.png", 32),
  sprite("pp-sort-desc", "sort-desc.png", 32),
  sprite("pp-gear", "gear.png", 32),
})

-- Stall gauge (Agriculture > Nutrients): 51 frames of a half-circle gauge, needle left to right.
do
  local frames = {}
  for i = 0, 50 do
    frames[#frames + 1] = {
      type = "sprite", name = "pp-gauge-" .. i, filename = "__production-plus__/graphics/stall-gauge.png",
      width = 400, height = 216, x = (i % 8) * 400, y = math.floor(i / 8) * 216, flags = { "gui" },
    }
  end
  data:extend(frames)
end

-- Belt walk tool (0.3.4): picked up from the traffic overlay's options. Click a belt to let
-- provider traces walk its whole line, Shift-click two belts for the stretch between them,
-- right-click to undo. Lives only in the cursor.
local belt_types = { "transport-belt", "underground-belt", "splitter", "linked-belt", "loader", "loader-1x1" }
local function belt_select(color)
  return { border_color = color, cursor_box_type = "entity", mode = { "any-entity" }, entity_type_filters = belt_types }
end
data:extend({
  {
    -- the game's cross-select image as the mouse cursor while the Belt walk tool is held
    type = "mouse-cursor",
    name = "pp-cross-select",
    filename = "__core__/graphics/cross-select-x32.png",
    hot_pixel_x = 16,
    hot_pixel_y = 16,
  },
  {
    type = "selection-tool",
    name = "pp-belt-walk-tool",
    mouse_cursor = "pp-cross-select",
    icon = "__core__/graphics/cross-select-x32.png",
    icon_size = 32,
    flags = { "only-in-cursor", "not-stackable", "spawnable" },
    hidden = true,
    stack_size = 1,
    select = belt_select({ 0.2, 0.9, 1 }),
    alt_select = belt_select({ 0.2, 0.9, 1 }),
    reverse_select = belt_select({ 1, 0.35, 0.3 }),
    alt_reverse_select = belt_select({ 1, 0.35, 0.3 }),
  },
})

local styles = data.raw["gui-style"].default
styles.pp_cell = {
  type = "frame_style",
  parent = "invisible_frame",
  padding = 0,
}
styles.pp_cell_selected = {
  type = "frame_style",
  parent = "pp_cell",
  graphical_set = {
    border = 1,
    filename = "__production-plus__/graphics/select.png",
    position = { 0, 0 },
    size = 8,
    scale = 1,
  },
}
-- Table rows: the same dark tile vanilla uses for statistics cells.
styles.pp_row = {
  type = "frame_style",
  parent = "invisible_frame",
  padding = 0,
  graphical_set = { base = { position = { 282, 17 }, corner_size = 8 } },
}

-- Dark page behind the rows, like statistics_scroll_pane (without its fixed cell tiling).
styles.pp_table_scroll = {
  type = "scroll_pane_style",
  parent = "scroll_pane",
  always_draw_borders = true,
  padding = 4,
  extra_padding_when_activated = 0,
  graphical_set = { base = { center = { position = { 42, 8 }, size = { 1, 1 } } } },
  background_graphical_set = { base = { center = { position = { 42, 8 }, size = { 1, 1 } } } },
}

-- Meter pieces, laid side by side: [track-left][red][divider][green][track-right].
-- Images are 13 x 13 (2 * corner_size + 1) like vanilla GUI tiles: corners stay, the middle stretches.
local function comp(file)
  return { base = { filename = "__production-plus__/graphics/" .. file, position = { 0, 0 }, corner_size = 6 } }
end
local function piece(name, file)
  styles[name] = {
    type = "frame_style",
    parent = "invisible_frame",
    padding = 0,
    height = 13,
    minimal_width = 0,
    graphical_set = comp(file),
  }
end
piece("pp_track_left", "track-left.png")
piece("pp_track_right", "track-right.png")
piece("pp_pill_red", "pill-red.png")
piece("pp_pill_green", "pill-green.png")
-- same pills with track-coloured corners, for when they end partway along the track
piece("pp_pill_red_inset", "pill-red-inset.png")
piece("pp_pill_green_inset", "pill-green-inset.png")
-- charge meter (fills from the left)
piece("pp_fill_green", "fill-green.png")
piece("pp_fill_red", "pill-red.png")
piece("pp_fill_green_full", "fill-green-full.png")
piece("pp_fill_red_full", "fill-red-full.png")
piece("pp_track_full", "track-full.png")
styles.pp_bar_mid = {
  type = "frame_style",
  parent = "invisible_frame",
  padding = 0,
  height = 13,
  width = 2,
  graphical_set = { base = { filename = "__production-plus__/graphics/mid.png", position = { 0, 0 }, size = { 2, 13 } } },
}

-- Left-click on the map, used only while a territory map-view session is running.
-- consuming = "none": the game and other mods still get the click.
data:extend { { type = "custom-input", name = "pp-map-click", key_sequence = "mouse-button-1", consuming = "none" } }
-- Shift-click on the map with the traffic overlay on: open the building or chest under the
-- cursor instead of selecting what the overlay draws there
data:extend { { type = "custom-input", name = "pp-map-shift-click", key_sequence = "SHIFT + mouse-button-1", consuming = "none" } }
data:extend {
  { type = "custom-input", name = "pp-wheel-in", key_sequence = "mouse-wheel-up", consuming = "none" },
  { type = "custom-input", name = "pp-wheel-out", key_sequence = "mouse-wheel-down", consuming = "none" },
  { type = "custom-input", name = "pp-trace-lock", key_sequence = "mouse-button-3", consuming = "none" },
  { type = "custom-input", name = "pp-any-right-click", key_sequence = "mouse-button-2", consuming = "none" },
}

-- graph keys: act on the graph under the mouse while the Production Plus window is open
data:extend {
  { type = "custom-input", name = "pp-graph-up", key_sequence = "UP", consuming = "none", order = "g1" },
  { type = "custom-input", name = "pp-graph-down", key_sequence = "DOWN", consuming = "none", order = "g2" },
}
data:extend {
  { type = "custom-input", name = "pp-wheel-pan-up", key_sequence = "SHIFT + mouse-wheel-up", consuming = "none", order = "g5" },
  { type = "custom-input", name = "pp-wheel-pan-down", key_sequence = "SHIFT + mouse-wheel-down", consuming = "none", order = "g6" },
  { type = "custom-input", name = "pp-wheel-spread-in", key_sequence = "CONTROL + mouse-wheel-up", consuming = "none", order = "g7" },
  { type = "custom-input", name = "pp-wheel-spread-out", key_sequence = "CONTROL + mouse-wheel-down", consuming = "none", order = "g8" },
  { type = "custom-input", name = "pp-wheel-time-back", key_sequence = "ALT + mouse-wheel-up", consuming = "none", order = "g9" },
  { type = "custom-input", name = "pp-wheel-time-fwd", key_sequence = "ALT + mouse-wheel-down", consuming = "none", order = "g9b" },
}

-- Power radius overlay: the game's own supply-area picture (blue, at the game's strength)
data:extend { { type = "sprite", name = "pp-supply-area", filename = "__base__/graphics/entity/small-electric-pole/electric-pole-radius-visualization.png",
  width = 12, height = 12, priority = "extra-high-no-scale", flags = { "no-crop" } } }
-- the heat map's soft glow (white, tinted when drawn)
data:extend { { type = "sprite", name = "pp-heat-glow", filename = "__production-plus__/graphics/heat-glow.png",
  width = 128, height = 128, priority = "extra-high-no-scale", flags = { "no-crop" } } }
