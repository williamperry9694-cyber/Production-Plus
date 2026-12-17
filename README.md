<img src="media/thumbnail.png" width="144" align="right">

# Production Plus
*by Reiji_Kishigami*

**Your production statistics, plus the number that actually matters: net. And a whole toolkit around it.**

Production Plus replaces the production window (same hotkey, same button) with a version that shows production, consumption **and net (produced minus consumed)** side by side, so one glance tells you what you're short on and what's piling up. Around that it adds sortable tables, flow charts, zoomable graphs with a crosshair and pins, Power, Logistics, Spoilage, Agriculture, Pollution / Spores and Enemy tabs for every planet, an electric network window, and a column of map overlays beside the minimap. It's built to look and feel like vanilla, and to be light enough that you won't notice it running, even in a megabase.

![Overview](media/00-overview.gif)

**[▶ Watch the 13-minute 0.3.0 demo (MP4)](media/demo.mp4)**

**New in 0.5.0:**
- **Map overlays, reworked:** one column beside the minimap with pages, a drawer for the active overlay's tools, greyed-out buttons that say why, and the same buttons in a box in the Production Plus window.
- **Three new overlays:** **Power radius** (every pole's supply area, unpowered networks in orange), **Lightning rod radius** (every rod and collector's protection area as one merged shape) and a **Heat map** (a temperature glow under every heat pipe, heating tower, reactor and heat exchanger, scaled to 2000 °C or higher with mods). All three draw only around the view on charted chunks; Keep leaves them on outside the map.
- **Graphs:** the crosshair stays on its line through crossings and catches peaks and valleys; middle click locks it on a line. Animated highlights, pins and zoom; pins that remember their moment (up to 10 a graph); zoom that follows a line; an overview window to drag around a graph's whole time scale.
- **Flow chart:** Ctrl + click any item to see what it's made from, what uses it, and whether it's short, with the reason.
- **Lighter:** the Power and Logistics tabs no longer freeze big bases, and background readings take turns.

**New in 0.4.3:** graphs now work like the game's own: a **crosshair** follows the mouse with a dot that slides along the nearest line (highlighted, the others dimmed) and a tooltip with its value and how long ago; **click** a graph to select lines like items in the column, each with a **pinned dot** that follows the crosshair and then rests at a mark you step with + / −; the **mouse wheel zooms** toward the dot (Shift + wheel moves), and the game view holds still while the window is open. All of this on every graph, the Power tab and network window included.

**New in 0.4.0:** new **Spoilage** and **Agriculture** tabs for Gleba (where things rot and why, your farms with a live view, the nutrient loop); one-page **Pollution / Spores** and **Enemy** views with a safe / close / under-attack banner; a redone **Power** tab with storm planets and a radar weather forecast; Production Plus's own **electric network window** when you click a pole; a redone **Items and Fluids** Table view; **graph zoom** up to 128×, centred on the lines, with keys and a reset; overlay panel pages and a **UI Tweaks** window; a **What's New** window in Settings; and much lighter **background work** (scans slow down while nobody's looking, so no more stutters).

**New in 0.3.5:** a **Belt walk tool** that marks everything feeding a belt; provider traces that go **through chests, balancers and undergrounds** and update the moment you change a belt; requester chests that **group by where they stand**, with a meter segment per chest and a **chest picker** in the details; an overlay that can **stay up after you close the map**; a **UI Tweaks** section to size the Production Plus window (85% to whatever fits your screen) and every overlay panel, with four loadouts; and robot **research bonuses** in the Logistics tab.

**New in 0.3.3:** the Power tab's third graph is now **Production vs demand**, with brownouts shaded red and full history the moment it opens.

**New in 0.3.2:** **power groups** (blocks of similar buildings that actually draw power, with adjustable cut-offs) on the map and in the Power tab, which moves to the Table view with three graphs; a **Cloud and enemies** graph and a one-line assessment in the Pollution Table view; a Pollution Net graph with full history; and more control over the map overlay panel (hide it, keep it beside the minimap, tuck it away, nudge it into place).

**New in 0.3.0** (0.3.1 fixes the traffic details panel's scroll position)**:** a **Logistics tab** for your robot networks and a **traffic overlay** on the map that draws every robot delivery route, shows which requester blocks are starving, and tells you whether it's because not enough is made or because the bots can't keep up.

Also new since 0.2.4: a Pollution Table view, a per-planet Enemy tab with Vulcanus demolisher territories, and an overlay panel that shows pollution sources, enemy bases, power producers and consumers, and territories right on the map.

---

## Features

### Production, consumption and net, side by side `0.1.0`
Every panel has its own graph, its own quality filter, and the same lines, colours and icons as vanilla. The Net panel shows deficits in red and surpluses in green, centred on a zero line.

### Every time scale `0.1.0`
5s to All, just like vanilla, with smooth, continuously gliding graphs. Each tab remembers its own time scale `0.3.0`.

![Time scales](media/01-time-scales.gif)

### Search `0.2.0`
Type to filter every panel at once. It matches translated names, so it works in any language and with any mod.

![Search](media/02-search.gif)

### Percentages or precise numbers `0.1.0`
Switch between exact rates and percentages with one click. In percent mode, production and consumption show each item's share of the total, and net shows a percentage of the item's own production.

![Percent and numbers](media/03-percent-numbers.gif)

### Graph one item, pin the ones you care about `0.2.0`
- **Click** an item to graph only that item. Click again to show everything.
- **Shift-click** to pin an item to the top of every panel, highlighted in yellow so you can always find it.
- Hover a line on the graph to highlight it.

![Select and pin](media/05-select-and-pin.gif)

### Table view `0.1.0`
One row per item: produced, consumed, net, average (1h), net %, capacity, net flow and a deficit/surplus meter. Click any column header to sort, and click again to reverse `0.2.0`.
- **Average (1h)** `0.2.2`: net per minute averaged over the last hour, whatever time scale you pick. Steadier than Net, so it shows how much surplus you can reliably take.

![Table view](media/06-table-sort.gif)

### Capacity and Net flow `0.2.4`
- **Capacity**: what your assemblers and furnaces could make per minute if they all ran, with modules, beacons and productivity included. Hover a value to see how many machines make it and how many are running right now.
- **Net flow**: capacity minus consumption, which is what Net would be with every machine running. If an item is red in Net only because a buffer is draining, Net flow shows green, so you know the setup can keep up. If Net flow is red too, you need more machines.

Machines are only scanned while the Table view is open, a few at a time in the background, and the result is cached for 5 minutes.

![Capacity and Net flow](media/15-capacity-netflow.gif)

### Lock and flip `0.2.0`
- **Lock** freezes the row order. Values keep updating, but rows stop jumping around.
- **Flip** reverses the sort, so the biggest surpluses come first instead of the biggest deficits.

![Lock and flip](media/10-lock-flip.gif)

### Quality `0.1.0`
Per panel: show every quality separately, merge them together, or pick a single quality.

![Quality](media/09-quality.gif)

### Power tab `0.2.0`
Every electric network on the surface in one list: production, demand, satisfaction, stored energy, accumulator charge and time until empty. Networks are labelled by direction and distance from spawn, and you can rename them. Since 0.3.2 the Power tab is in the Table view.
- Click a network to graph it on its own. Idle networks are hidden, with one click to show them.
- **Three graphs** `0.3.2`: production per building type, consumption per building type, and **Production vs demand** `0.3.3`: production (yellow) and demand (blue) on one axis, with any brownout shaded red between them. It reads the game's own history, so it's full the moment the tab opens.
- **Producer and consumer groups** `0.3.2`: blocks of similar buildings (any tier, within about 16 tiles of each other) with what they draw or make right now. Click a group to graph that building type alone, double-click to show it on the map, and untick it to leave it off the map overlay. Inserters, loaders and buildings under 50 kW never form groups.

![Power networks](media/07-power-networks.gif)

### Find producers and consumers on the map `0.2.0`
Each network has two buttons, one that takes you to its **producers** and one to its **consumers**. Nearby buildings are outlined as a cluster, and clicking again jumps to the next cluster.

![Find on map](media/08-find-on-map.gif)

### CSV export `0.2.0`
Exports the current view to `script-output/production-plus/` for spreadsheets.

![CSV](media/11-csv.gif)

### Pollution tab `0.2.1`
**Emitted**, **Absorbed** and **Net** panels show which buildings put out pollution and what soaks it up: ground, trees and spawners. Spores on Gleba are shown the same way.
- The **Net graph** `0.2.3` shows the whole surface's balance. Since 0.3.2 it's a thick net line around zero (red while the cloud grows, green while it shrinks) with emitted and absorbed as thin lines, and it has full history from the game's statistics the moment it opens.
- In the Net list, emitters are red and absorbers green `0.2.3`. The summary shows the totals and the amount currently on the surface, and Net turns green when the cloud is shrinking.
- Search, pins, click-to-graph, lock and flip all work here too.

![Pollution tab](media/12-pollution.gif)

### Pollution Table view `0.2.5`
- **Cloud and enemies** `0.3.2`: three strips on one time axis. **Pollution on surface** (dashed where it's estimated backwards from today's total, solid once recorded), **cloud size** in chunks with the spawners inside it, and **pollution absorbed by spawners**, with a red mark for every enemy group that sets off, an estimate of biters sent per minute, and the last group with a map button. A one-line **assessment** above them sums it up (cloud growing or shrinking, nests absorbing, the next nest, attack pressure), coloured green, amber or red. Cloud size, spawners in the cloud and enemy groups are recorded in the background from when you install the mod.

Under the graph:
- **Enemy contact:** spawners on your map inside the cloud, how much pollution they absorb, and how far the nearest spawner outside is from the cloud's edge, with a button to show them on the map.
- **Sources:** every polluting building type with its count, emitted, share and per-building amount, and a button that shows it on the map (click again for the next cluster). What absorbs the pollution is listed below.
- **Dirtiest products:** pollution per minute and per 1,000 made for each item, counting the building that makes it.

Planets where pollution does nothing (Vulcanus, Fulgora, Aquilo, platforms) say so instead of showing empty panels. Buildings are only scanned while this view is open, and cached for 5 minutes.

![Pollution Table view](media/20-pollution-table.webp)

### Enemy tab (Table view) `0.2.1`
- **Evolution:** evolution over time for the selected planet, plus how much of it comes from **time**, **pollution** and **spawner kills**. The game keeps no evolution history, so the mod records it, starting from when you install it.
- **Expansion, as seen by your radars:** an estimated countdown to the next expansion, the size of the last settler party, new bases seen, and a button to show the newest ones on the map. Anything outside radar coverage isn't counted.
- **Evolution stage:** one lane each for base types, every spawner's units and worms, on a shared 0–100% scale. Each lane shows where every stage starts, what that lane makes right now and what comes next. It's read from the game data, so modded enemies (Bob's Enemies, Rampant) and Gleba's pentapods work too.

![Enemy tab](media/14-enemy.gif)

### Demolisher territories (Vulcanus) `0.2.6`
The Enemy tab shows what matters on each planet. On Vulcanus it's a map and a list of the territories touching your safe area: direction and distance from spawn, which demolisher guards it, how close it is to your nearest building, and where the demolisher is.
- Click a territory to focus the map on it. **Show in map view** opens the real map with its outline and patrol route.
- The demolisher is drawn where your radars see it, or as a predicted circle along its route that grows the longer it goes unseen.

![Vulcanus territories](media/19-enemy-vulcanus.webp)

![Territories on the map](media/18-territories.webp)

### Map overlay panel `0.2.6`
A row of buttons under the map-view toggles shows every group of one kind on the planet you're looking at: **pollution sources, enemy bases, power producers, power consumers, territories** and, since 0.3.0, **logistics traffic**. Step through the groups in the panel beside the surfaces list, or click a box on the map. In the zoomed-in view the buttons move into a column beside the minimap `0.3.0`.
- **Power groups** `0.3.2`: producers and consumers are shown as blocks of similar buildings. Active groups are outlined, idle ones dashed as potential big draws. **Min** and **Max** cut-offs (per overlay, in MW, with −/+ buttons) hide the small and the huge.
- **Your panel, your way** `0.3.2`: in the settings you can hide the panel, keep it beside the minimap in map view too (with a ▶ button that tucks it away behind the minimap), and nudge the bar and the column into place separately.

![Pollution sources on the map](media/16-overlay-pollution.webp)

![Power producers and consumers on the map](media/17-overlay-power.webp)

![Enemy bases in your pollution](media/21-enemy-bases.webp)

### Logistics tab `0.3.0`
Every logistic network on the planet in one list: roboports, logistic and construction bots, how busy they are, and five checks (supply, charging, requests, storage, flow). Rename a network and the name stays with its roboports. The graphs show bots (total, busy, waiting to charge) and deliveries per minute for the top items.

Five sub-tabs, each with four summary numbers, a table and an explanation of the row you pick:
- **Bots:** how busy they are, items moved, trip length, which items keep the bots busy and the headroom left.
- **Charging:** queues and roboports low on energy.
- **Flow:** routes grouped by item, with distances and the routes that would be better as a belt.
- **Requests:** what's missing, what's delivered and made, the cause, and how many of the machine that makes it (assembler, furnace, foundry…) to add.
- **Storage:** fill per chest, and items nothing requests and where they are.

**Research bonuses** `0.3.5`: the Bots sub-tab also shows your robot speed, cargo and battery research, and each tile's tooltip lists what every logistic robot type in the network goes from and to. Every summary tile now explains how its number is worked out when you hover it.

![Logistics: research tiles](media/33-research-tiles.webp)

![Logistics: Bots with research](media/32-logistics-research.webp)

![Logistics: Bots](media/22-logistics-bots.webp)

![Logistics: Flow](media/23-logistics-flow.webp)

![Logistics: Requests](media/24-logistics-requests.webp)

![Logistics: Storage](media/25-logistics-storage.webp)

### Logistics traffic overlay `0.3.0`
The robot deliveries on the map, at a glance.
- **Requester blocks** are grouped by what they request, so a block shows up even when nothing reaches it. A bar shows how full the requests are: yellow when the bots are short, red when the network doesn't have enough.
- **Chests that stand together form one area** `0.3.5`, whatever they hold: a gap of up to 3 tiles joins them (requesters and providers alike), and chests with the same requests still join up to 16 tiles apart. The box hugs its chests, and a requester area's bar is a **meter with one segment per chest**, each filled to that chest's own requests in its own colour.
- **Provider chests** are traced back over inserters, loaders and belts to the machines that feed them, and grouped by those machines. *Belt walk length* in the settings sets how far it follows a belt.
- **Routes** are lines between ports on the areas' borders, coloured by item, in three weights by items per minute, with dots moving in the direction of travel.
- **Click a line, an area or a chest** to see its chests: a comb connects the port to every chest it serves, the other routes fade back, and a label shows the item and rate.
- **Overlapping boxes** `0.3.5`: the first click picks the smallest box under the cursor and each further click on the same spot steps to the next, like the power overlay. Clicking a chest of the selected box (or its meter segment) picks that chest: it's outlined in its own colour and the rest of the area steps back, without moving the view. **Shift-click** opens the building under the cursor; a plain click never does.
- **Details:** click an area to see each item's fill, what's on the way, what's stored in the network and where, whether it's short because not enough is made or because the bots aren't bringing it fast enough, which machines feed it, and what to do about it. For providers it shows the machines behind them, how many are running and why the others are idle.
- **Chest picker** `0.3.5`: in an area's details, arrows and a list step through All chests and each chest (number, contents and how full it is). With one chest picked, the details are about that chest only. Click the name at the top to centre the map on it, keeping your zoom.
- **Stay in map view** lets you zoom in close without switching to the world view; **Show in world view** keeps the overlay when you do.
- **Keep after closing the map** `0.3.5`: the overlay stays on in the normal view, on whatever planet you're on, until you turn it off. Outside the map it only shows (clicks go to the game), and its panel stays beside the minimap with its collapse button.
- Overlays stay open when you open a building or chest `0.3.5`.

It only redraws what changed, and only moves the dots that are on screen.

![Chest picker](media/34-chest-picker.webp)

![One area, one meter segment per chest](media/35-chest-meter.webp)

### Belt walk tool and provider traces `0.3.5`
A third button in the traffic options picks up the **Belt walk tool** (a white cross).
- **Click a belt** to mark everything feeding it, walking backwards up the belt through undergrounds, splitters and balancers, every branch that feeds it. **Shift-click** two belts to mark just the stretch between them, and **right-click** to unmark. Marked belts show as a bold cyan line with port dots at their ends, and they're saved with the map. The settings show how many are marked, with Clear all.
- **Provider traces** walk marked belts without counting them toward the belt walk length, so a provider at the end of a very long belt still finds its machines. Selecting a provider shows the belts its trace walked in the item's colour.
- Traces go **through chests in between** (provider ← chest ← machines), at most 2 chests deep, following only the items found on the belt and in the provider, so a filter splitter is respected.
- Traces and the tool cross **scripted belt balancers** (Belt Balancer 2/3, Better Belt Balancer and similar) as one hop, and **underground belts** whichever end they reach first, modded ones included.
- **Belt changes update right away:** building, rotating, flipping or removing a belt piece redoes the traces running past it, and a new piece that feeds a marked belt (side-loads included) joins the mark.

![Traffic overlay](media/26-traffic-overlay.webp)

![Routes and labels](media/27-traffic-routes.webp)

![Details panel](media/28-traffic-details.webp)

![Combs and moving dots](media/29-traffic-combs.webp)

### Settings `0.2.1`
The gear button at the end of the control row opens the settings:
- **Window mode** `0.2.0`**:** Production Plus by default, Vanilla by default, or Production Plus only.
- **Graph scale** `0.2.1`**:** fits the graphs to your screen, from 50% to 300% in 5% steps. While settings are open, each graph shows a yellow frame, so you can see when it just touches the edges of its box.
- **Belt walk length** `0.3.0`**:** how many belt pieces the traffic overlay follows upstream from a provider chest, 300 by default.
- **Map overlay panel** `0.3.2`**:** show or hide it, keep it beside the minimap (collapsible), and a bar offset and a column offset to nudge each position 4 px at a time (Shift: 20 px).

Since 0.3.2 the settings are grouped by what they affect. All are saved per player and follow you across saves.

**UI Tweaks** `0.3.5`: a collapsible section for everything that positions or sizes the UI, grouped by where it shows.
- **Production Plus window width and height**, in percent of the standard size, from 85% / 80% up to what fits your screen. Everything fills the window at any size: graphs, lists, cells, Logistics tiles and panes, Pollution strips and the Vulcanus map. Text and buttons keep their size.
- **Overlay panel** in each position (map view, beside the minimap, map closed): button size (20–80 px), map bar width, and offsets for the panel and its option box. Nudges move 4 px, 1 px with Ctrl, 20 px with Shift.
- **Four loadouts** save and load every tuning value, and **Reset all** puts them back after a confirmation.
- The settings window scrolls, updates in place and remembers where you drag it.

![UI Tweaks](media/30-ui-tweaks.webp)

![Production Plus window at 85%](media/31-window-size.webp)

![Settings and graph scale](media/13-settings-graph-scale.gif)

### The window stays put `0.3.5`
The Production Plus window stays open when you open or close the map. Esc and its close button still close it, and a "show on map" button inside it still closes it on purpose.

### Vanilla is one click away `0.1.0`
The **Vanilla view** button opens the original window, which has its own button to come straight back. Window mode in the settings lets you choose:
- Production Plus by default
- Vanilla by default, with Production Plus one click away
- Production Plus only

![Vanilla switch](media/04-vanilla-switch.gif)

---

## Performance
Performance came first in every decision. The window only does work while it's open, the lists refresh in small slices spread across ticks, unchanged values are never rewritten, and the graphs are drawn once and panned rather than redrawn. Type `/pp-perf` (0.2.0) with the window open to see exactly what it costs on your save.

## Compatibility
- Factorio 2.1. Works with Space Age, Quality and overhaul mods (Angel's, Bob's and others).
- Safe to add to an existing save, and safe to remove.
- Multiplayer-safe: all state is per player.

---

More on [GitHub](https://github.com/williamperry9694-cyber/Production-Plus)
