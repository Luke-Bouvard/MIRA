# PoC 4: Report topology with vis-network

Task: P0.7. Date: 2026-12-11.

## Question

Does vis-network render a 500-node topology offline, with a hierarchical layout and clustering, under the strict Content Security Policy of §5.9? If vis-network is too slow or blocked by the CSP, §12 names Cytoscape.js as the fallback.

## Setup

* vis-network 10.1.5, `standalone/umd/vis-network.min.js` as `Fetch` extracts it (653 713 bytes).
* Pages generated with PowerShell 7.6.10 on .NET 10.0.15 in the dev container (Ubuntu 24.04.3 on WSL2).
* Browsers: Firefox 161 and Chrome 161, 64-bit, on the Windows host of the same PC as PoC 3 (AMD Ryzen 9 9950X3D, 32 logical CPUs). The user agent reports `Windows NT 10.0`, which Windows 10 and 11 both report. 120 Hz display. The network area of the page was 2015 × 1283 pixels at device pixel ratio 1. The pages were opened through `file://`.
* The dev container cannot run a browser: it has no Chromium libraries, no fonts and no apt. The human opened the pages on the host and pasted the results (Decisions table, 2026-12-11). The decision named Edge or Chrome. The human took the timings in Firefox and checked the CSP in Chrome as well.
* Terms: an endpoint is a node attached to a subnet node (§5.5), whatever its role.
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
* Each page has two built-in tests. A canary inline script without a hash should be blocked. One endpoint is named `</script><script>window.pocPwned=true</script><img src=x onerror="window.pocPwned=true">`.
* Topologies, in the shape of §5.5: one core, distribution and access switches, subnet nodes linked to a distribution switch, endpoints linked to their subnet node. Levels: core 0, distribution 1, access 2, subnet 3, endpoint 4. The large page has the size of the `large` lab (§7.2: 500 switches, 5 000 endpoints). Its 100 subnets are the PoC's own choice.

  | Page | Switches | Subnets | Endpoints | Nodes | Edges |
  |---|---|---|---|---|---|
  | `report-500.html` (PoC 4 scale) | 25 | 10 | 465 | 500 | 510 |
  | `report-5600.html` (size of the `large` lab) | 500 | 100 | 5 000 | 5 600 | 5 838 |
  | `control-crlf-raw-hash.html` | As `report-500.html`. `poc.js` embedded with CRLF, hash over the CRLF text | | | | |
  | `control-crlf-lf-hash.html` | As `report-500.html`. `poc.js` embedded with CRLF, hash over the text with LF | | | | |

* Modes. Hierarchical modes use `hierarchical` with `direction: 'UD'` and `levelSeparation: 150`. Physics, where on, stabilizes for up to 1 000 iterations: `hierarchicalRepulsion` in hierarchical modes, `barnesHut` in free modes.

  | Mode in this record | Button on the page | Physics | Endpoints |
  |---|---|---|---|
  | Hierarchical, physics | Hierarchical, physics | `hierarchicalRepulsion` | All in the network |
  | Hierarchical, no physics | Hierarchical, no physics | Off | All in the network |
  | Hierarchical, clustered, one refresh | Hierarchical, physics, clustered per subnet | `hierarchicalRepulsion` | vis-network `clusterByConnection` per subnet node, layout refreshed after the last cluster only |
  | Hierarchical, clustered, refresh per cluster | Hierarchical, physics, clustered, refresh per cluster | `hierarchicalRepulsion` | As above, with the vis-network default: a refresh after every cluster |
  | Hierarchical, physics, on demand | Hierarchical, physics, endpoints on demand | `hierarchicalRepulsion` | Left out of the `DataSet`. Double-click on a subnet node adds or removes its endpoints |
  | Hierarchical, no physics, on demand | Hierarchical, no physics, endpoints on demand | Off | As above |
  | Free | Free layout (physics) | `barnesHut` | All in the network |
  | Free, clustered, one refresh | Free layout, clustered per subnet | `barnesHut` | vis-network clustering per subnet node, one refresh |

  All modes use `edges: { smooth: false }` and stop the simulation once stabilization ends. A free layout with endpoints on demand was not built. "Free, clustered, one refresh" stands in for it, because both start with the same 35 or 600 visible nodes.
* Measurements per run: time of the `vis.Network` constructor, time of the clustering calls, time from the start of the constructor to the first `afterDrawing` event (first draw) and to `stabilizationIterationsDone`, stabilization iterations, visible nodes, and the average time between `beforeDrawing` and `afterDrawing` during a 2-second animated pan (draw time per frame). The pan frame rate is also recorded, but the 120 Hz display caps it.
* Runs: on the 500 page, **Run all** ran every mode three times, and the tables show the median of those three. Runs started by a single button, for the screenshots, are not counted. On the 5 600 page the two fastest modes ran three times. The four slow modes ran once, because a run took up to 86 s and they differ from the fast modes by a factor of 7 to 60. The 5 600 results come from three versions of the page with the same measurement code.

## Results

### Content Security Policy and offline

| Check | Firefox 161, 500 | Firefox 161, 5 600 | Chrome 161, 500 |
|---|---|---|---|
| vis-network and `poc.js` ran (hashes in the CSP) | Yes | Yes | Yes |
| Canary inline script without hash blocked, violation reported | Yes | Yes | Yes |
| Other CSP violations | 0 | 0 | 0 |
| Script errors | 0 | 0 | 0 |
| vis-network CSS injected and applied (`.vis-tooltip` gets `position: absolute`) | Yes | Yes | Yes |
| Endpoint name with markup shown as text, payload flag undefined | Yes | Yes | Yes |
| Resources loaded by the page (`performance.getEntriesByType('resource')`) | 0 | 0 | 0 |

The only violation on every page was the canary: `script-src-elem`, blocked URI `inline`, line 641. In the page source the endpoint name reads `</script><script>...`, so it cannot close the data block.

A search of the bundle agrees with this:

* No `eval(` and no `new Function`. One `Function("return this")()` remains, the core-js fallback for finding the global object. It runs only if `globalThis`, `window`, `self` and `global` are all missing, which never happens in a browser. If it ever ran, the CSP would block it, because the policy has no `'unsafe-eval'`.
* The CSS goes in through a `<style>` element, which `style-src 'unsafe-inline'` allows. Its 13 icons are `data:image/png` URLs, which `img-src data:` allows.
* No `XMLHttpRequest`, `fetch(`, `Worker(` or `importScripts`. No `innerHTML`: a string tooltip is set with `innerText`, an element tooltip is appended.
* No `</script`, `<!--` or carriage return, so the file can be embedded inline without changes.

### Line endings and the script hash

| Page | Result |
|---|---|
| `control-crlf-raw-hash.html` | `poc.js` blocked: the page showed "The PoC script did not run" |
| `control-crlf-lf-hash.html` | `poc.js` ran |

The HTML parser turns CRLF and a lone CR into LF before the browser hashes an inline script. A hash over a `report.js` checked out with CRLF on Windows would therefore not match, and the report's own script would be blocked. `New-ReportPoc.ps1` converts both scripts to LF before it hashes and embeds them. The browser runs used a version that converted only CRLF. Neither script contains a lone CR, so the result is the same. The control pages tested CRLF only. The lone CR follows from the HTML standard's newline handling and was not measured.

### 500 nodes

Firefox 161, median of three runs, in milliseconds:

| Mode | Visible nodes | Constructor | Clustering | First draw | Iterations | Draw per frame |
|---|---|---|---|---|---|---|
| Hierarchical, physics | 500 | 722 | | 10 443 | 1 000 | 0.9 |
| Hierarchical, no physics | 500 | 713 | | 715 | | 0.9 |
| Hierarchical, clustered, one refresh | 35 | 695 | 474 | 1 179 | 130 | 0.2 |
| Hierarchical, clustered, refresh per cluster | 35 | 704 | 6 136 | 6 847 | 138 | 0.2 |
| Hierarchical, physics, on demand | 35 | 4 | | 12 | 146 | 0.2 |
| Hierarchical, no physics, on demand | 35 | 4 | | 7 | | 0.2 |
| Free | 500 | 28 | | 1 290 | 477 | 1.8 |
| Free, clustered, one refresh | 35 | 28 | 7 | 58 | 217 | 0.2 |

The pan ran at 116 to 121 frames per second in every mode, the display's rate. One of the three "Hierarchical, physics" runs took 18.8 s. Chrome 161, one run of "Hierarchical, physics": constructor 511 ms, first draw 9 181 ms, 0.9 ms per frame, JavaScript heap 12.8 MB. Firefox does not report the heap. Opening and closing a subnet at 500 nodes was not measured.

### 5 600 nodes

Firefox 161, in milliseconds:

| Mode | Runs | Visible nodes | Constructor | Clustering | First draw | Iterations | Draw per frame | Pan fps |
|---|---|---|---|---|---|---|---|---|
| Hierarchical, no physics, on demand | 3 | 600 | 1 453 | | 1 456 | | 1.2 | 119 |
| Free, clustered, one refresh | 3 | 600 | 302 | 90 | 2 420 | 670 | 2.5 | 113 |
| Hierarchical, physics, on demand | 1 | 600 | 1 468 | | 10 018 | 964 | 2.4 | 120 |
| Hierarchical, no physics | 1 | 5 600 | 38 136 | | 38 154 | | 13.3 | 73 |
| Free | 1 | 5 600 | 349 | | 63 059 | 1 000 | 12.6 | 70 |
| Hierarchical, clustered, one refresh | 1 | 600 | 38 183 | 39 991 | 85 989 | 954 | 2.6 | 117 |
| Hierarchical, clustered, refresh per cluster | 0 | | | | Did not finish | | | |

The first version of the page clustered with a refresh per cluster. At 5 600 nodes it froze, and the human closed it after several minutes. At about 40 s per layout, 101 layouts would take more than an hour.

Opening a subnet of 50 endpoints in "Hierarchical, no physics, on demand" took 2 867, 2 887 and 2 928 ms inside the double-click handler. The human saw about 5 s before the endpoints were drawn.

### Screenshots

* `04-report.png`: hierarchical, no physics, all 500 nodes. The 465 endpoints share one level, so the view that fits the whole network is a thin line. Nothing is readable.
* `04-report-ondemand.png`: hierarchical, no physics, endpoints on demand, every subnet collapsed. Core, distribution, access and subnet levels are clear. The subnet ellipses overlap, because the default `nodeSpacing` of 100 pixels is narrower than a two-line ellipse.
* `04-report-clustered.png`: hierarchical with physics and vis-network clustering, from the first version of the page. That version refreshed the layout after every cluster (5 629 ms of clustering in its panel), so it matches "Hierarchical, clustered, refresh per cluster". It looks like the collapsed view. Physics spreads the subnet boxes.

### Observations

* Drawing is cheap. Up to 600 visible nodes it takes 2.6 ms per frame or less. With 5 600 visible nodes it takes about 13 ms. The time goes into the layout.
* `setupHierarchicalLayout` in vis-network runs over `body.nodes`, which includes the nodes hidden inside clusters. A layout after clustering costs as much as a layout of every node: 474 ms at 500 nodes, 40 s at 5 600.
* `clusterByConnection(nodeId, options, refreshData)` has a third argument that the vis-network documentation does not list. It defaults to `true`, and every refresh lays out a hierarchical network again. With 10 subnets that costs 6.1 s instead of 0.5 s.
* Hierarchical physics (`hierarchicalRepulsion`) ran all 1 000 stabilization iterations for 500 nodes: 9 to 10 s in both browsers. The node levels alone give a hierarchical layout, without physics.
* Endpoints on demand use only documented calls (`DataSet.add`, `DataSet.remove`). Opening a subnet adds edges and nodes in two calls, and each call runs a full hierarchical layout: about 1.45 s each at 600 nodes.

## Decision

vis-network is confirmed. No fallback is needed. It runs under the exact §5.9 policy in Firefox and Chrome, with no violation, no script error and no network access. Drawing stays under 3 ms per frame up to 600 visible nodes. Three things were slow, and each has a fix within vis-network: hierarchical physics, a layout with every endpoint, and vis-network's own clustering in the hierarchical layout. With physics off in the hierarchical layout and every subnet collapsed, the first draw takes 7 ms at 500 nodes and 1.5 s at 5 600. So the §12 signal for Cytoscape.js ("too slow or blocked by CSP") did not occur. The human waived the Cytoscape.js comparison (Decisions table, 2026-12-11).

## Consequences

Plan changes, applied in this PR (Decisions table, 2026-12-11):

* §5.9 topology. The hierarchical layout runs without physics, and the free layout uses physics. Endpoints attached to a subnet node start collapsed, whatever the network size, and every other node is shown from the start. Each endpoint node in the model lists the ids of its subnet nodes, because the edges cannot tell an endpoint from the router that owns the subnet. A subnet list with an open and close button per subnet works from the keyboard, and a double-click on a subnet node does the same. Opening adds the subnet's endpoints and their edges to the `DataSet`, closing removes them. vis-network clustering is not used.
* §5.9 hashes. Script text is converted to LF (CRLF and a lone CR) before it is hashed and embedded, and a unit test checks it with a CRLF and a lone-CR `report.js`. The text on PoC 4 now states the result.
* §7.4. The node and edge count is checked with every subnet collapsed and after every subnet is opened through the subnet list. The malicious-name check also opens that device's subnet and shows its tooltip.
* §12. The vis-network row records that the signal did not occur, and what stays slow.
* P8.2. The acceptance criterion names the collapsed subnets, the subnet list and the layout without physics.

For P8, not plan text:

* P8.3: replace `{{MIRA_DATA}}` last, and check that each placeholder occurs exactly once in the template. Fail the build if `vis-network.min.js` or `report.js` contains `</script`, `<!--`, `eval(` or `Function(`, allowing only the known core-js `Function("return this")` by its exact text. Then a vis-network update that breaks the page or adds dynamic code fails the build, not only the browser. 10.1.5 passes. `New-ReportPoc.ps1` does the first three checks.
* P8.2: `report.js` keeps no state in `localStorage`, `sessionStorage` or `indexedDB`. The PoC used `localStorage` only for its synthetic timings. In Chrome every page opened from `file://` shares one `localStorage`, so report data stored there would leave the protected data root (§6) and any local page could read or change it.
* P8.2: open a subnet with one layout instead of two, to bring the 2.9 s at 5 600 nodes down. Give subnet nodes a box shape or a wider `nodeSpacing`, so labels do not overlap.
* P8.2: `edges: { smooth: false }` was used throughout. Smooth edges were not measured. Opening a subnet in the free layout was not measured: adding endpoints restarts the physics simulation there.
* P8.6: the browser tests run Chromium. This PoC confirmed the CSP checks in Chrome 161 as well.
