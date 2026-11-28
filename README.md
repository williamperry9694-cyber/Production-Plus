<img src="media/thumbnail.png" width="144" align="right">

# Production Plus
*by Reiji_Kishigami*

**Your production statistics, plus the number that actually matters: net.**

Production Plus replaces the production window (same hotkey, same button) with a version that shows production, consumption **and net (produced minus consumed)** side by side. One glance tells you what you're short on and what's piling up. It's built to look and feel like vanilla, and to be light enough that you won't notice it running, even in a megabase.

![Overview](media/00-overview.gif)

**[▶ Watch the 6-minute demo (MP4)](media/demo.mp4)**

**New in 0.2.4:** Capacity and Net flow columns in the Table view: see what your machines *could* make, and whether a deficit is a real shortage or just a buffer draining.

---

## Features

### Production, consumption and net, side by side `0.1.0`
Every panel has its own graph, its own quality filter, and the same lines, colours and icons as vanilla. The Net panel shows deficits in red and surpluses in green, centred on a zero line.

### Every time scale `0.1.0`
5s to All, just like vanilla, with smooth, continuously gliding graphs.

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
Every electric network on the surface in one list: production, demand, satisfaction, stored energy, accumulator charge and time until empty. Networks are labelled by direction and distance from spawn, and you can rename them.
- Click a network to graph it on its own, with a minimap preview.
- Idle networks are hidden, with one click to show them.

![Power networks](media/07-power-networks.gif)

### Find producers and consumers on the map `0.2.0`
Each network has two buttons, one that takes you to its **producers** and one to its **consumers**. Nearby buildings are outlined as a cluster, and clicking again jumps to the next cluster.

![Find on map](media/08-find-on-map.gif)

### CSV export `0.2.0`
Exports the current view to `script-output/production-plus/` for spreadsheets.

![CSV](media/11-csv.gif)

### Pollution tab `0.2.1`
**Emitted**, **Absorbed** and **Net** panels show which buildings put out pollution and what soaks it up: ground, trees and spawners. Spores on Gleba are shown the same way.
- The **Net graph** `0.2.3` shows the whole surface's balance: total emitted (red), total absorbed (green), and a dashed trend of the pollution on the surface on its own scale. It fills in from when you open the tab.
- In the Net list, emitters are red and absorbers green `0.2.3`. The summary shows the totals and the amount currently on the surface, and Net turns green when the cloud is shrinking.
- Search, pins, click-to-graph, lock and flip all work here too.

![Pollution tab](media/12-pollution.gif)

### Enemy tab (Table view) `0.2.1`
- **Evolution:** evolution over time for the selected planet, plus how much of it comes from **time**, **pollution** and **spawner kills**. The game keeps no evolution history, so the mod records it, starting from when you install it.
- **Expansion, as seen by your radars:** an estimated countdown to the next expansion, the size of the last settler party, new bases seen, and a button to show the newest ones on the map. Anything outside radar coverage isn't counted.
- **Evolution stage:** one lane each for base types, every spawner's units and worms, on a shared 0–100% scale. Each lane shows where every stage starts, what that lane makes right now and what comes next. It's read from the game data, so modded enemies (Bob's Enemies, Rampant) and Gleba's pentapods work too.

![Enemy tab](media/14-enemy.gif)

### Settings `0.2.1`
The gear button at the end of the control row opens the settings:
- **Window mode** `0.2.0`**:** Production Plus by default, Vanilla by default, or Production Plus only.
- **Graph scale** `0.2.1`**:** fits the graphs to your screen, from 50% to 300% in 5% steps. While settings are open, each graph shows a yellow frame, so you can see when it just touches the edges of its box.

Both are saved per player and follow you across saves.

![Settings and graph scale](media/13-settings-graph-scale.gif)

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
