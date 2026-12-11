/*
 * MIRA PoC 4 (task P0.7). Not shipped.
 * Renders the generated topology with vis-network under the strict CSP of plan 5.9,
 * measures each layout mode and checks that the CSP is active. Values reach the page
 * only through textContent, as plan 5.9 requires for report.js.
 */
(function () {
  'use strict';

  var violations = [];
  document.addEventListener('securitypolicyviolation', function (e) {
    violations.push({
      directive: e.effectiveDirective || e.violatedDirective,
      blockedURI: e.blockedURI,
      line: e.lineNumber,
      column: e.columnNumber
    });
    showChecks();
  });

  var scriptErrors = [];
  window.addEventListener('error', function (e) {
    scriptErrors.push(String(e.message) + ' (' + e.filename + ':' + e.lineno + ')');
    showChecks();
  });
  window.addEventListener('unhandledrejection', function (e) {
    scriptErrors.push('Unhandled rejection: ' + String(e.reason));
    showChecks();
  });

  // cluster: 'deferred' refreshes vis-network once after the last cluster, 'each' after every
  // cluster (the vis-network default). onDemand leaves endpoints out until their subnet opens.
  var MODES = {
    'hier': { label: 'Hierarchical, physics', hierarchical: true, physics: true, cluster: false, onDemand: false },
    'hier-static': { label: 'Hierarchical, no physics', hierarchical: true, physics: false, cluster: false, onDemand: false },
    'hier-cluster': { label: 'Hierarchical, physics, clustered per subnet', hierarchical: true, physics: true, cluster: 'deferred', onDemand: false },
    'hier-cluster-each': { label: 'Hierarchical, physics, clustered, refresh per cluster', hierarchical: true, physics: true, cluster: 'each', onDemand: false },
    'hier-ondemand': { label: 'Hierarchical, physics, endpoints on demand', hierarchical: true, physics: true, cluster: false, onDemand: true },
    'hier-static-ondemand': { label: 'Hierarchical, no physics, endpoints on demand', hierarchical: true, physics: false, cluster: false, onDemand: true },
    'free': { label: 'Free layout (physics)', hierarchical: false, physics: true, cluster: false, onDemand: false },
    'free-cluster': { label: 'Free layout, clustered per subnet', hierarchical: false, physics: true, cluster: 'deferred', onDemand: false }
  };
  var RUN_TIMEOUT_MS = 180000;
  var PAN_MS = 2000;

  var GROUPS = {
    core: { shape: 'box', color: { background: '#1f4e79', border: '#16365a' }, font: { color: '#ffffff' } },
    distribution: { shape: 'box', color: { background: '#2e75b6', border: '#1f4e79' }, font: { color: '#ffffff' } },
    access: { shape: 'box', color: { background: '#9dc3e6', border: '#2e75b6' } },
    subnet: { shape: 'ellipse', color: { background: '#e2f0d9', border: '#548235' } },
    endpoint: { shape: 'dot', size: 6, color: { background: '#bfbfbf', border: '#7f7f7f' }, font: { size: 10 } }
  };

  var model = null;
  var network = null;
  var busy = false;
  var runs = [];
  var expansions = [];
  var queue = [];
  var endpointIds = new Set();
  var membersBySubnet = {};
  var container = document.getElementById('network');
  var panel = document.getElementById('panel');
  var ui = {};

  function el(tag, text, className) {
    var e = document.createElement(tag);
    if (text !== undefined && text !== null) { e.textContent = String(text); }
    if (className) { e.className = className; }
    return e;
  }

  function median(values) {
    var v = values.filter(function (x) { return typeof x === 'number' && isFinite(x); }).sort(function (a, b) { return a - b; });
    if (v.length === 0) { return null; }
    var m = Math.floor(v.length / 2);
    return v.length % 2 ? v[m] : (v[m - 1] + v[m]) / 2;
  }

  function fmt(x, digits) {
    return (x === null || x === undefined) ? '' : Number(x).toFixed(digits === undefined ? 0 : digits);
  }

  function pause(ms) {
    return new Promise(function (resolve) { setTimeout(resolve, ms); });
  }

  // Tooltips are DOM elements filled with textContent (plan 5.9), never HTML strings.
  function tooltip(n) {
    var box = document.createElement('div');
    var rows = [['Name', n.label], ['Kind', n.group], ['IP', n.ip], ['MAC', n.mac], ['Model', n.model]];
    rows.forEach(function (r) {
      if (r[1] !== null && r[1] !== undefined && r[1] !== '') { box.appendChild(el('div', r[0] + ': ' + r[1])); }
    });
    return box;
  }

  function visNode(n, onDemand) {
    var label = (onDemand && n.group === 'subnet') ? n.label + '\n' + n.memberCount + ' hosts' : n.label;
    return { id: n.id, label: label, level: n.level, group: n.group, title: tooltip(n) };
  }

  function visNodes(mode) {
    return model.nodes
      .filter(function (n) { return !(mode.onDemand && endpointIds.has(n.id)); })
      .map(function (n) { return visNode(n, mode.onDemand); });
  }

  function visEdges(mode) {
    return model.edges
      .filter(function (e) { return !(mode.onDemand && endpointIds.has(e.to)); })
      .map(function (e) { return { from: e.from, to: e.to }; });
  }

  function indexModel() {
    model.nodes.forEach(function (n) { if (n.group === 'endpoint') { endpointIds.add(n.id); } });
    var byId = {};
    model.nodes.forEach(function (n) { byId[n.id] = n; });
    model.edges.forEach(function (e) {
      if (!endpointIds.has(e.to)) { return; }
      if (!membersBySubnet[e.from]) { membersBySubnet[e.from] = []; }
      membersBySubnet[e.from].push(byId[e.to]);
    });
  }

  // Endpoints on demand: double-click a subnet node to add or remove its endpoints.
  function toggleSubnet(subnetId, nodes, edges) {
    var members = membersBySubnet[subnetId] || [];
    if (members.length === 0) { return; }
    var open = nodes.get(members[0].id) !== null;
    var edgeId = function (m) { return 'ondemand:' + subnetId + '>' + m.id; };
    var t = performance.now();
    if (open) {
      edges.remove(members.map(edgeId));
      nodes.remove(members.map(function (m) { return m.id; }));
    } else {
      edges.add(members.map(function (m) { return { id: edgeId(m), from: subnetId, to: m.id }; }));
      nodes.add(members.map(function (m) { return visNode(m, true); }));
    }
    var ms = performance.now() - t;
    expansions.push({ subnet: subnetId, hosts: members.length, action: open ? 'close' : 'open', ms: Math.round(ms * 10) / 10 });
    ui.status.textContent = (open ? 'Closed ' : 'Opened ') + subnetId + ': ' + members.length + ' hosts in ' + Math.round(ms) + ' ms.';
    showOutput();
  }

  function options(mode) {
    return {
      groups: GROUPS,
      edges: { smooth: false, color: { color: '#a6a6a6' }, width: 1 },
      interaction: { hover: true, tooltipDelay: 150, hideEdgesOnDrag: true },
      layout: mode.hierarchical
        ? { hierarchical: { enabled: true, direction: 'UD', levelSeparation: 150 } }
        : { hierarchical: false },
      physics: mode.physics ? { enabled: true, stabilization: { enabled: true, iterations: 1000, updateInterval: 50 } } : false
    };
  }

  // One cluster per subnet node: the subnet node and its endpoints (plan 5.9).
  // clusterByConnection has a third argument, refreshData, that the vis-network documentation
  // does not list. It defaults to true, and every refresh lays out a hierarchical network again.
  // 'deferred' passes false for every cluster but the last.
  function clusterSubnets(net, how) {
    var subnets = model.nodes.filter(function (n) { return n.group === 'subnet'; });
    subnets.forEach(function (n, i) {
      var refresh = how === 'each' || i === subnets.length - 1;
      var box = document.createElement('div');
      box.appendChild(el('div', 'Subnet: ' + n.label));
      box.appendChild(el('div', 'Hosts: ' + n.memberCount));
      box.appendChild(el('div', 'Double-click to open'));
      net.clusterByConnection(n.id, {
        joinCondition: function (parentOptions, childOptions) { return childOptions.group === 'endpoint'; },
        clusterNodeProperties: {
          id: 'cluster:' + n.id,
          label: n.label + '\n' + n.memberCount + ' hosts',
          group: 'subnet',
          shape: 'box',
          level: n.level,
          title: box
        }
      }, refresh);
    });
  }

  function destroyNetwork() {
    if (network !== null) {
      network.destroy();
      network = null;
    }
  }

  function measurePan(net) {
    return new Promise(function (resolve) {
      var frames = 0;
      var drawMs = 0;
      var before = null;
      function onBefore() { before = performance.now(); }
      function onAfter() {
        frames++;
        if (before !== null) { drawMs += performance.now() - before; before = null; }
      }
      net.on('beforeDrawing', onBefore);
      net.on('afterDrawing', onAfter);
      var start = performance.now();
      var scale = net.getScale();
      var view = net.getViewPosition();
      net.once('animationFinished', function () {
        net.off('beforeDrawing', onBefore);
        net.off('afterDrawing', onAfter);
        var seconds = (performance.now() - start) / 1000;
        resolve({ fps: frames / seconds, drawMs: frames ? drawMs / frames : null });
      });
      net.moveTo({ position: { x: view.x + 200 / scale, y: view.y }, scale: scale, animation: { duration: PAN_MS, easingFunction: 'linear' } });
    });
  }

  function runOnce(modeKey) {
    return new Promise(function (resolve) {
      destroyNetwork();
      var mode = MODES[modeKey];
      var result = {
        mode: modeKey, prepMs: null, ctorMs: null, clusterMs: null, firstDrawMs: null, stableMs: null,
        iterations: null, visibleNodes: null, panFps: null, drawMs: null, heapMB: null, timedOut: false
      };
      var tPrep = performance.now();
      var nodes = new vis.DataSet(visNodes(mode));
      var edges = new vis.DataSet(visEdges(mode));
      result.prepMs = performance.now() - tPrep;

      var finished = false;
      var firstDrawAt = null;
      var stableAt = null;
      var timer = null;

      var t0 = performance.now();
      network = new vis.Network(container, { nodes: nodes, edges: edges }, options(mode));
      result.ctorMs = performance.now() - t0;
      if (mode.cluster) {
        var tc = performance.now();
        clusterSubnets(network, mode.cluster);
        result.clusterMs = performance.now() - tc;
      }
      var net = network;
      net.on('doubleClick', function (p) {
        if (p.nodes.length !== 1) { return; }
        if (net.isCluster(p.nodes[0])) { net.openCluster(p.nodes[0]); return; }
        if (mode.onDemand) { toggleSubnet(p.nodes[0], nodes, edges); }
      });

      function finish() {
        if (finished) { return; }
        finished = true;
        clearTimeout(timer);
        result.visibleNodes = Object.keys(net.getPositions()).length;
        measurePan(net).then(function (pan) {
          result.panFps = pan.fps;
          result.drawMs = pan.drawMs;
          if (performance.memory) { result.heapMB = performance.memory.usedJSHeapSize / 1048576; }
          net.fit();
          resolve(result);
        });
      }

      function maybeDone() {
        if (firstDrawAt !== null && (stableAt !== null || !mode.physics)) { finish(); }
      }

      net.on('stabilizationProgress', function (p) { result.iterations = p.iterations; });
      net.once('stabilizationIterationsDone', function () {
        stableAt = performance.now();
        result.stableMs = stableAt - t0;
        net.stopSimulation();
        maybeDone();
      });
      net.on('afterDrawing', function () {
        if (firstDrawAt === null) {
          firstDrawAt = performance.now();
          result.firstDrawMs = firstDrawAt - t0;
          maybeDone();
        }
      });
      timer = setTimeout(function () {
        if (finished) { return; }
        result.timedOut = true;
        finished = true;
        net.stopSimulation();
        resolve(result);
      }, RUN_TIMEOUT_MS);
    });
  }

  // A mode that throws is recorded as a failed run, so the remaining modes still run.
  function safeRun(key) {
    return runOnce(key).catch(function (err) {
      var message = String((err && err.message) || err);
      scriptErrors.push(MODES[key].label + ': ' + message);
      showChecks();
      return { mode: key, error: message };
    });
  }

  function setBusy(value, text) {
    busy = value;
    ui.buttons.forEach(function (b) { b.disabled = value; });
    ui.status.textContent = text;
  }

  // Results survive a frozen tab: they are stored after every run. A run that was still going
  // when the page closed comes back as abandoned, with the time it had been running.
  function storeKey() {
    return 'mira-poc04-' + model.meta.name;
  }

  function saveState(running) {
    try {
      localStorage.setItem(storeKey(), JSON.stringify({ runs: runs, expansions: expansions, queue: queue, running: running || null }));
    } catch (e) {
      ui.status.textContent = 'Results cannot be stored in this browser: ' + e.message;
    }
  }

  function loadState() {
    var raw = null;
    try { raw = localStorage.getItem(storeKey()); } catch (e) { return; }
    if (!raw) { return; }
    var s = JSON.parse(raw);
    runs = s.runs || [];
    expansions = s.expansions || [];
    queue = s.queue || [];
    if (s.running) {
      runs.push({ mode: s.running.mode, abandoned: true, abandonedAfterMs: Date.now() - s.running.startedAt });
      queue = queue.filter(function (k) { return k !== s.running.mode; });
      saveState(null);
    }
  }

  function clearResults() {
    if (busy) { return; }
    runs = [];
    expansions = [];
    queue = [];
    saveState(null);
    showResults();
    ui.status.textContent = 'Results cleared.';
  }

  function runAll() {
    if (busy) { return; }
    if (queue.length === 0) {
      runs = [];
      expansions = [];
      model.meta.runModes.forEach(function (k) {
        for (var r = 0; r < model.meta.runsPerMode; r++) { queue.push(k); }
      });
    }
    var total = queue.length;
    var done = 0;
    showResults();
    function next() {
      if (queue.length === 0) {
        saveState(null);
        setBusy(false, 'Done. Copy the results below.');
        return;
      }
      var key = queue.shift();
      done++;
      setBusy(true, 'Run ' + done + ' of ' + total + ': ' + MODES[key].label);
      saveState({ mode: key, startedAt: Date.now() });
      pause(300).then(function () { return safeRun(key); }).then(function (r) {
        runs.push(r);
        saveState(null);
        showResults();
        next();
      });
    }
    next();
  }

  function runSingle(key) {
    if (busy) { return; }
    setBusy(true, 'Running ' + MODES[key].label);
    saveState({ mode: key, startedAt: Date.now() });
    pause(300).then(function () { return safeRun(key); }).then(function (r) {
      runs.push(r);
      saveState(null);
      showResults();
      var hint = MODES[key].onDemand ? ' Double-click a subnet to add or remove its hosts.' : (MODES[key].cluster ? ' Double-click a cluster to open it.' : '');
      setBusy(false, 'Shown: ' + MODES[key].label + '.' + hint);
    });
  }

  function cssCheck() {
    var probe = el('div', null, 'vis-tooltip');
    document.body.appendChild(probe);
    var position = getComputedStyle(probe).position;
    document.body.removeChild(probe);
    return position === 'absolute';
  }

  function collectChecks() {
    var canaryReported = violations.some(function (v) { return v.blockedURI === 'inline'; });
    var marked = model.nodes.filter(function (n) { return n.id === model.meta.payloadNodeId; })[0];
    return {
      appScriptRan: true,
      visLoaded: typeof vis !== 'undefined' && typeof vis.Network === 'function',
      canaryBlocked: window.pocCanaryRan !== true,
      canaryViolationReported: canaryReported,
      unexpectedViolations: Math.max(0, violations.length - (canaryReported ? 1 : 0)),
      visCssApplied: cssCheck(),
      payloadIsText: !!marked && marked.label === model.meta.payload && window.pocPwned !== true,
      networkResources: performance.getEntriesByType('resource').length,
      scriptErrors: scriptErrors.length
    };
  }

  function showChecks() {
    if (!ui.checks || !model) { return; }
    var c = collectChecks();
    var rows = [
      ['PoC script ran (its hash is in the CSP)', c.appScriptRan, c.appScriptRan],
      ['vis-network loaded (its hash is in the CSP)', c.visLoaded, c.visLoaded],
      ['Canary inline script without hash blocked', c.canaryBlocked, c.canaryBlocked],
      ['CSP violation reported for the canary', c.canaryViolationReported, c.canaryViolationReported],
      ['Other CSP violations', c.unexpectedViolations, c.unexpectedViolations === 0],
      ['vis-network CSS injected and applied', c.visCssApplied, c.visCssApplied],
      ['Device name with markup kept as text', c.payloadIsText, c.payloadIsText],
      ['Resources loaded by the page', c.networkResources, c.networkResources === 0],
      ['Script errors', c.scriptErrors, c.scriptErrors === 0]
    ];
    var body = el('tbody');
    rows.forEach(function (r) {
      var tr = el('tr');
      tr.appendChild(el('td', r[0]));
      tr.appendChild(el('td', String(r[1]), r[2] ? 'pass' : 'fail'));
      body.appendChild(tr);
    });
    violations.forEach(function (v) {
      var tr = el('tr');
      tr.appendChild(el('td', 'Violation: ' + v.directive + ' ' + v.blockedURI));
      tr.appendChild(el('td', 'line ' + v.line + ':' + v.column));
      body.appendChild(tr);
    });
    scriptErrors.forEach(function (m) {
      var tr = el('tr');
      tr.appendChild(el('td', 'Error: ' + m));
      tr.appendChild(el('td', ''));
      body.appendChild(tr);
    });
    ui.checks.replaceChildren(body);
    showOutput();
  }

  function showResults() {
    var head = el('tr');
    ['Mode', 'Runs', 'Visible nodes', 'Constructor ms', 'Cluster ms', 'First draw ms', 'Stabilized ms', 'Iterations', 'Draw ms per frame', 'Pan fps', 'Heap MB'].forEach(function (h) {
      head.appendChild(el('th', h));
    });
    var thead = el('thead');
    thead.appendChild(head);
    var tbody = el('tbody');
    Object.keys(MODES).forEach(function (key) {
      var rs = runs.filter(function (r) { return r.mode === key; });
      if (rs.length === 0) { return; }
      var pick = function (name) { return median(rs.map(function (r) { return r[name]; })); };
      var timedOut = rs.some(function (r) { return r.timedOut; });
      var failed = rs.some(function (r) { return r.error; });
      var abandoned = rs.filter(function (r) { return r.abandoned; });
      var abandonedText = abandoned.length ? ' (abandoned after ' + fmt(abandoned[0].abandonedAfterMs / 1000) + ' s)' : '';
      var tr = el('tr');
      [
        MODES[key].label + (timedOut ? ' (timed out)' : '') + (failed ? ' (error)' : '') + abandonedText, rs.length, fmt(pick('visibleNodes')), fmt(pick('ctorMs')),
        fmt(pick('clusterMs')), fmt(pick('firstDrawMs')), fmt(pick('stableMs')), fmt(pick('iterations')),
        fmt(pick('drawMs'), 1), fmt(pick('panFps')), fmt(pick('heapMB'))
      ].forEach(function (v) { tr.appendChild(el('td', v)); });
      tbody.appendChild(tr);
    });
    ui.results.replaceChildren(thead, tbody);
    showOutput();
  }

  function showOutput() {
    if (!ui.output) { return; }
    ui.output.value = JSON.stringify({
      page: model.meta.name,
      vis: model.meta.visVersion,
      userAgent: navigator.userAgent,
      viewport: container.clientWidth + 'x' + container.clientHeight + '@' + window.devicePixelRatio,
      checks: collectChecks(),
      violations: violations,
      errors: scriptErrors,
      runs: runs.map(function (r) {
        var out = {};
        Object.keys(r).forEach(function (k) { out[k] = typeof r[k] === 'number' ? Math.round(r[k] * 10) / 10 : r[k]; });
        return out;
      }),
      expansions: expansions
    });
  }

  function copyOutput() {
    ui.output.select();
    if (navigator.clipboard) {
      navigator.clipboard.writeText(ui.output.value).then(function () { ui.status.textContent = 'Results copied.'; });
    }
  }

  function buildPanel() {
    var m = model.meta;
    panel.appendChild(el('p', m.nodeCount + ' nodes, ' + m.edgeCount + ' edges, ' + m.subnetCount + ' subnets. vis-network ' + m.visVersion + '.'));
    var controls = el('div');
    controls.id = 'controls';
    ui.buttons = [];
    function button(text, handler) {
      var b = el('button', text);
      b.type = 'button';
      b.addEventListener('click', handler);
      controls.appendChild(b);
      ui.buttons.push(b);
    }
    button('Run all (' + m.runsPerMode + (m.runsPerMode === 1 ? ' run' : ' runs') + ' per mode)', runAll);
    m.runModes.forEach(function (key) {
      button(MODES[key].label, function () { runSingle(key); });
    });
    button('Fit', function () { if (network) { network.fit(); } });
    button('Copy results', copyOutput);
    button('Clear results', clearResults);
    panel.appendChild(controls);
    ui.status = el('p', 'Run all measures: ' + m.runModes.map(function (k) { return MODES[k].label; }).join('; ') + '.');
    ui.status.id = 'status';
    panel.appendChild(ui.status);
    panel.appendChild(el('h2', 'Checks'));
    ui.checks = el('table');
    panel.appendChild(ui.checks);
    panel.appendChild(el('h2', 'Medians'));
    ui.results = el('table');
    panel.appendChild(ui.results);
    panel.appendChild(el('h2', 'Results (JSON)'));
    ui.output = el('textarea');
    ui.output.readOnly = true;
    panel.appendChild(ui.output);
  }

  function init() {
    document.getElementById('blocked').hidden = true;
    model = JSON.parse(document.getElementById('mira-data').textContent);
    buildPanel();
    loadState();
    indexModel();
    showChecks();
    showResults();
    if (queue.length > 0) {
      ui.status.textContent = 'Run all was interrupted: ' + queue.length + ' runs left. Click Run all to continue.';
    } else if (model.meta.initialMode) {
      runSingle(model.meta.initialMode);
    } else {
      ui.status.textContent = 'Nothing rendered yet. Choose a mode, or Run all.';
    }
  }

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', init);
  } else {
    init();
  }
  // The canary violation arrives as a separate task after parsing: refresh the checks.
  window.addEventListener('load', showChecks);
}());
