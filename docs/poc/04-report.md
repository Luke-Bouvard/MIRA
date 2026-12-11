# PoC 4: Report topology with vis-network

Task: P0.7. Date: 2026-12-11.

## Question

Does vis-network render a 500-node topology offline, with a hierarchical layout and clustering, under the strict Content Security Policy of §5.9? If vis-network is too slow or blocked by the CSP, §12 names Cytoscape.js as the fallback.

## Setup

* vis-network 10.1.5, `standalone/umd/vis-network.min.js` as `Fetch` extracts it (653 713 bytes).
* Firefox 161 and Chrome 161 on Windows 64-bit, on the same PC as PoC 3 (AMD Ryzen 9 9950X3D, 32 logical CPUs). 120 Hz display. The network area of the page was 2015 × 1283 pixels at device pixel ratio 1. The pages were opened through `file://`.
* The dev container cannot run a browser: it has no Chromium libraries, no fonts and no apt. The human opened the pages on the host and pasted the results (Decisions table, 2026-12-11).
* Scripts in `poc/04-report/`:

  | File | Role |
  |---|---|
  | `New-ReportPoc.ps1` | Generates the topology, builds the pages and checks every page's script hashes against its CSP |
  | `template.html` | Page with the four §5.9 placeholders, plus `{{POC_HEADING}}` for the page title |
  | `poc.js` | Renders and measures each mode, runs the checks, stores results in `localStorage` after every run |

  ```bash
  pwsh -NoProfile -Command './build/build.ps1 -Task Fetch'   # vis-network into src/Mira/Data/report/vendor/
  pwsh -NoProfile -File ./poc/04-report/New-ReportPoc.ps1     # pages into out/poc04/
  ```

  Open a page, click **Run all**, then **Copy results**.
* The pages are built the way §5.9 builds the report. The model is JSON from `ConvertTo-Json -Depth 12 -Compress -EscapeHandling EscapeHtml` in `<script type="application/json" id="mira-data">`. vis-network and `poc.js` are inline. A `<meta http-equiv="Content-Security-Policy">` holds the exact §5.9 policy with the SHA-256 of both scripts. The model JSON is replaced last, so text in the data cannot be taken for a placeholder. Tooltips are DOM elements filled with `textContent`.
* Each page has two built-in tests. A canary inline script without a hash should be blocked. One host is named `</script><script>window.pocPwned=true</script><img src=x onerror="window.pocPwned=true">`.
* Topologies, in the shape of §5.5: one core, distribution and access switches, subnet nodes linked to a distribution switch, hosts linked to their subnet node. Levels: core 0, distribution 1, access 2, subnet 3, host 4.

  | Page | Switches | Subnets | Hosts | Nodes | Edges |
  |---|---|---|---|---|---|
  | `report-500.html` (PoC 4 scale) | 25 | 10 | 465 | 500 | 510 |
  | `report-5600.html` (`large` lab, §7.2) | 500 | 100 | 5 000 | 5 600 | 5 838 |
  | `control-crlf-raw-hash.html` | As `report-500.html`. `poc.js` embedded with CRLF, hash over the CRLF text | | | | |
  | `control-crlf-lf-hash.html` | As `report-500.html`. `poc.js` embedded with CRLF, hash over the text with LF | | | | |

* Modes:

  | Mode | Layout | Physics | Hosts |
  |---|---|---|---|
  | Hierarchical, physics | `hierarchical`, `direction: 'UD'`, `levelSeparation: 150` | `hierarchicalRepulsion`, stabilization up to 1 000 iterations | All |
  | Hierarchical, no physics | As above | Off | All |
  | Hierarchical, clustered, one refresh | As above | As above | vis-network `clusterByConnection` per subnet node, layout refreshed after the last cluster only |
  | Hierarchical, clustered, refresh per cluster | As above | As above | As above, with the vis-network default: a refresh after every cluster |
  | Hierarchical, physics, hosts on demand | As above | As above | Left out of the `DataSet`. Double-click on a subnet node adds or removes its hosts |
  | Hierarchical, no physics, hosts on demand | As above | Off | As above |
  | Free | No hierarchy | `barnesHut`, stabilization up to 1 000 iterations | All |
  | Free, clustered, one refresh | No hierarchy | As above | vis-network clustering per subnet node, one refresh |

  All modes use `edges: { smooth: false }` and stop the simulation once stabilization ends.
* Measurements per run: time of the `vis.Network` constructor, time of the clustering calls, time from the start of the constructor to the first `afterDrawing` event (first draw) and to `stabilizationIterationsDone`, stabilization iterations, visible nodes, and the average time between `beforeDrawing` and `afterDrawing` during a 2-second animated pan (draw time per frame). The pan frame rate is also recorded, but the 120 Hz display caps it.
* Runs: three per mode on the 500 page, and the tables show the median. On the 5 600 page the two fastest modes ran three times. The four slow modes ran once, because a run took up to 86 s and they differ from the fast modes by a factor of 7 to 60. The 5 600 results come from three versions of the page with the same measurement code.

## Results

### Content Security Policy and offline

| Check | Firefox 161, 500 | Firefox 161, 5 600 | Chrome 161, 500 |
|---|---|---|---|
| vis-network and `poc.js` ran (hashes in the CSP) | Yes | Yes | Yes |
| Canary inline script without hash blocked, violation reported | Yes | Yes | Yes |
| Other CSP violations | 0 | 0 | 0 |
| Script errors | 0 | 0 | 0 |
| vis-network CSS injected and applied (`.vis-tooltip` gets `position: absolute`) | Yes | Yes | Yes |
| Host name with markup shown as text, payload flag undefined | Yes | Yes | Yes |
| Resources loaded by the page (`performance.getEntriesByType('resource')`) | 0 | 0 | 0 |

The only violation on every page was the canary: `script-src-elem`, blocked URI `inline`, line 641. In the page source the host name reads `</script><script>...`, so it cannot close the data block.

A search of the bundle agrees with this:

* No `eval(` and no `new Function`. One `Function("return this")()` remains, the core-js fallback for finding the global object. It runs only if `globalThis`, `window`, `self` and `global` are all missing, which never happens in a browser.
* The CSS goes in through a `<style>` element, which `style-src 'unsafe-inline'` allows. Its 13 icons are `data:image/png` URLs, which `img-src data:` allows.
* No `XMLHttpRequest`, `fetch(`, `Worker(` or `importScripts`. No `innerHTML`: a string tooltip is set with `innerText`, an element tooltip is appended.
* No `</script`, `<!--` or carriage return, so the file can be embedded inline without changes.

### CRLF and the script hash

| Page | Result |
|---|---|
| `control-crlf-raw-hash.html` | `poc.js` blocked: the page showed "The PoC script did not run" |
| `control-crlf-lf-hash.html` | `poc.js` ran |

The HTML parser turns CRLF into LF before the browser hashes an inline script. A hash over a `report.js` checked out with CRLF on Windows would therefore not match, and the report's own script would be blocked. `New-ReportPoc.ps1` converts both scripts to LF before it hashes and embeds them.

### 500 nodes

Firefox 161, median of three runs, in milliseconds:

| Mode | Visible nodes | Constructor | Clustering | First draw | Iterations | Draw per frame |
|---|---|---|---|---|---|---|
| Hierarchical, physics | 500 | 722 | | 10 443 | 1 000 | 0.9 |
| Hierarchical, no physics | 500 | 713 | | 715 | | 0.9 |
| Hierarchical, clustered, one refresh | 35 | 695 | 474 | 1 179 | 130 | 0.2 |
| Hierarchical, clustered, refresh per cluster | 35 | 704 | 6 136 | 6 847 | 138 | 0.2 |
| Hierarchical, physics, hosts on demand | 35 | 4 | | 12 | 146 | 0.2 |
| Hierarchical, no physics, hosts on demand | 35 | 4 | | 7 | | 0.2 |
| Free | 500 | 28 | | 1 290 | 477 | 1.8 |
| Free, clustered, one refresh | 35 | 28 | 7 | 58 | 217 | 0.2 |

The pan ran at 116 to 121 frames per second in every mode, the display's rate. One of the three "Hierarchical, physics" runs took 18.8 s. Chrome 161, one run of "Hierarchical, physics": constructor 511 ms, first draw 9 181 ms, 0.9 ms per frame, JavaScript heap 12.8 MB. Firefox does not report the heap.

### 5 600 nodes

Firefox 161, in milliseconds:

| Mode | Runs | Visible nodes | Constructor | Clustering | First draw | Iterations | Draw per frame | Pan fps |
|---|---|---|---|---|---|---|---|---|
| Hierarchical, no physics, hosts on demand | 3 | 600 | 1 453 | | 1 456 | | 1.2 | 119 |
| Free, clustered, one refresh | 3 | 600 | 302 | 90 | 2 420 | 670 | 2.5 | 113 |
| Hierarchical, physics, hosts on demand | 1 | 600 | 1 468 | | 10 018 | 964 | 2.4 | 120 |
| Hierarchical, no physics | 1 | 5 600 | 38 136 | | 38 154 | | 13.3 | 73 |
| Free | 1 | 5 600 | 349 | | 63 059 | 1 000 | 12.6 | 70 |
| Hierarchical, clustered, one refresh | 1 | 600 | 38 183 | 39 991 | 85 989 | 954 | 2.6 | 117 |
| Hierarchical, clustered, refresh per cluster | 0 | | | | Did not finish | | | |

The first version of the page clustered with a refresh per cluster. At 5 600 nodes it froze, and the human closed it after several minutes. At about 40 s per layout, 101 layouts would take more than an hour.

Opening a subnet of 50 hosts in "Hierarchical, no physics, hosts on demand" took 2 867, 2 887 and 2 928 ms inside the double-click handler. The human saw about 5 s before the hosts were drawn.

### Screenshots

* `04-report.png`: hierarchical, no physics, all 500 nodes. The 465 hosts share one level, so the view that fits the whole network is a thin line. Nothing is readable.
* `04-report-ondemand.png`: hierarchical, no physics, hosts on demand, every subnet collapsed. Core, distribution, access and subnet levels are clear. The subnet ellipses overlap, because the default `nodeSpacing` of 100 pixels is narrower than a two-line ellipse.
* `04-report-clustered.png`: hierarchical with physics, vis-network clustering, from the first version of the page. It looks like the collapsed view. Physics spreads the subnet boxes.

### Observations

* Drawing is cheap. Up to 600 visible nodes it takes 2.6 ms per frame or less. With 5 600 visible nodes it takes about 13 ms. The time goes into the layout.
* `setupHierarchicalLayout` in vis-network runs over `body.nodes`, which includes the nodes hidden inside clusters. A layout after clustering costs as much as a layout of every node: 474 ms at 500 nodes, 40 s at 5 600.
* `clusterByConnection(nodeId, options, refreshData)` has a third argument that the vis-network documentation does not list. It defaults to `true`, and every refresh lays out a hierarchical network again. With 10 subnets that costs 6.1 s instead of 0.5 s.
* Hierarchical physics (`hierarchicalRepulsion`) ran all 1 000 stabilization iterations for 500 nodes: 9 to 10 s in both browsers. The node levels alone give a hierarchical layout, without physics.
* Hosts on demand use only documented calls (`DataSet.add`, `DataSet.remove`). Opening a subnet adds edges and nodes in two calls, and each call runs a full hierarchical layout: about 1.45 s each at 600 nodes.

## Decision

vis-network is confirmed. No fallback is needed. It runs under the exact §5.9 policy in Firefox and Chrome, with no violation, no script error and no network access. Drawing stays under 3 ms per frame up to 600 visible nodes. Three things were slow, and each has a fix within vis-network: hierarchical physics, a layout with every host, and vis-network's own clustering in the hierarchical layout. With physics off in the hierarchical layout and every subnet collapsed, the first draw takes 7 ms at 500 nodes and 1.5 s at 5 600. So the §12 signal for Cytoscape.js ("too slow or blocked by CSP") did not occur, and Cytoscape.js was not tested.

## Consequences

Plan changes, applied in this PR (Decisions table, 2026-12-11):

* §5.9 topology. The hierarchical layout runs without physics, and the free layout uses physics. Every subnet starts collapsed, whatever the network size. The subnet node shows its host count, and a double-click adds or removes its hosts and their edges through the `DataSet`. vis-network clustering is not used.
* §5.9 hashes. Script text is converted to LF before it is hashed and embedded. The text on PoC 4 now states the result.
* §7.4. The node and edge count is checked with every subnet collapsed and after every subnet is opened.
* §12. The vis-network row records that the signal did not occur.
* P8.2. The acceptance criterion names the collapsed subnets and the layout without physics.

For P8, not plan text:

* P8.3: replace `{{MIRA_DATA}}` last, and check that each placeholder occurs exactly once in the template. Fail the build if `vis-network.min.js` or `report.js` contains `</script` or `<!--`, so a vis-network update cannot break the page. 10.1.5 contains neither. `New-ReportPoc.ps1` does all three.
* P8.2: open a subnet with one layout instead of two, to bring the 2.9 s at 5 600 nodes down. Give subnet nodes a box shape or a wider `nodeSpacing`, so labels do not overlap.
* P8.2: a host linked to more than one subnet node exists once in the `DataSet`. `report.js` must not add it twice when a second subnet opens, and must not remove it while another open subnet still shows it.
* P8.2: `edges: { smooth: false }` was used throughout. Smooth edges were not measured.
* P8.6: the browser tests run Chromium. This PoC confirmed the CSP checks in Chrome 161 as well.
