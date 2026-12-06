"use strict";

const data = JSON.parse(document.getElementById("telemetry").textContent);
const topology = data.topology;
const screenByID = Object.assign(Object.create(null), topology.screens);
const samples = Object.assign(Object.create(null), data.screens);
const names = Object.keys(screenByID);
const groups = [...topology.groups];
const extra = Object.keys(samples).filter(id => id && !Object.hasOwn(screenByID, id));
if (extra.length) {
  groups.push({ title: "Outras telas registradas", screens: extra });
  for (const id of extra) screenByID[id] = [humanize(id), "form", [], []];
}
const groupName = new Map(groups.flatMap(group => group.screens.map(id => [id, group.title])));
const page = Object.fromEntries([
  "settings", "library", "history", "updates", "browse"
].map(id => [id, screenByID[id][0]]));
const number = new Intl.NumberFormat("pt-BR");
const decimal = new Intl.NumberFormat("pt-BR", { maximumFractionDigits: 2 });
const percentage = new Intl.NumberFormat("pt-BR", { style: "percent", maximumFractionDigits: 1 });
const dateLabel = new Intl.DateTimeFormat("pt-BR", { day: "2-digit", month: "short", timeZone: "UTC" });
const blank = { visits: 0, controls: [], operations: [], stalls: 0, incoming: [], outgoing: [], visit: {}, stall: {} };
const inputURL = new URL(window.location.href);
const requestedScreen = inputURL.searchParams.get("screen");
const state = {
  screen: Object.hasOwn(screenByID, requestedScreen) ? requestedScreen : "library",
  layer: "visits", journey: 0, evidence: 0, history: [],
};
const maxVisits = Math.max(1, ...Object.values(samples).map(row => row.visits));
const systemNames = {
  crash: "Encerramentos inesperados",
  hang: "Travamentos reportados",
  hang_metric: "Intervalos de travamento",
  cpu_exception: "Exceções de CPU",
  disk_write_exception: "Exceções de gravação",
  launch_diagnostic: "Diagnósticos de abertura",
  time_to_first_draw: "Tempo até a primeira renderização",
  model_store_recovered: "Recuperações do banco local",
};
const results = {
  success: "Concluída", empty: "Sem resultado", failure: "Falha", abandoned: "Abandono",
  cancelled: "Cancelada", offline: "Sem conexão", timeout: "Tempo limite", blocked: "Bloqueada", unavailable: "Indisponível",
};
const layers = {
  visits: { title: "Uso", legend: [["none","Sem visitas"],["low","Baixo"],["medium","Médio"],["high","Alto"]] },
  faults: { title: "Falhas", legend: [["none","Sem operações avaliáveis"],["good","Sem falhas observadas"],["bad","Com falhas"]] },
  stalls: { title: "Congelamentos", legend: [["none","Sem registros"],["some","Com congelamentos observados"]] },
  latency: { title: "Lentidão", legend: [["none","Sem operações concluídas"],["good","Abaixo de 1 s"],["medium","De 1 a menos de 3 s"],["bad","3 s ou mais"]] },
};

function humanize(id) {
  const text = id.replaceAll("_", " ");
  return text.charAt(0).toUpperCase() + text.slice(1);
}

function el(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text !== undefined) node.textContent = text;
  return node;
}

function action(text, handler, className) {
  const button = el("button", className, text);
  button.type = "button";
  button.addEventListener("click", handler);
  return button;
}

function chip(text, level) {
  const item = el("span", "chip", text);
  item.dataset.level = level;
  return item;
}

function fmt(value) { return value == null ? "—" : number.format(value); }
function duration(ms) {
  if (ms == null) return "—";
  if (ms < 1000) return decimal.format(ms) + " ms";
  if (ms < 60000) return decimal.format(ms / 1000) + " s";
  return decimal.format(ms / 60000) + " min";
}
function label(id) { return screenByID[id]?.[0] ?? humanize(id); }
function byID(id) { return document.getElementById(id); }
function jump(id) { location.hash = id; }

function dataTable(parent, headers, rows, empty) {
  if (!rows.length) {
    parent.replaceChildren(el("p", "blank", empty));
    return;
  }
  const wrapper = el("div", "table-scroll");
  const table = el("table");
  const header = table.createTHead().insertRow();
  for (const name of headers) {
    const cell = el("th", "", name);
    cell.scope = "col";
    header.append(cell);
  }
  const body = table.createTBody();
  for (const row of rows) {
    const tr = body.insertRow();
    for (const value of row) {
      const cell = tr.insertCell();
      if (value instanceof HTMLElement) cell.append(value);
      else cell.textContent = value;
    }
  }
  wrapper.append(table);
  parent.replaceChildren(wrapper);
}

function overview() {
  byID("days").value = data.days;
  if (data.build && !data.builds.includes(data.build)) data.builds.push(data.build);
  byID("build").append(...data.builds.map(build => new Option(build, build)));
  byID("build").value = data.build;
  byID("refresh").href = location.pathname + location.search + location.hash;
  const t = data.totals;
  if (data.build) byID("dataset-note").textContent = "Telemetria operacional · Versão " + data.build;
  for (const [metric, value, note, tone] of [
    ["Visitas registradas", fmt(t.visits), fmt(t.screens) + " telas com visitas no período", ""],
    ["Falhas de operação", fmt(t.faults), "Inclui rede, bloqueios e tempo limite", "fault"],
    ["Congelamentos observados", fmt(t.stalls), "Espera de 1 s ou mais na fila principal", "stall"],
    ["Latência das operações · p95", duration(t.operationsP95), "Somente operações concluídas", ""],
  ]) {
    const card = el("article", "card stat");
    card.dataset.tone = tone;
    card.append(el("h2", "stat-label", metric), el("strong", "", value), el("p", "", note));
    byID("stats").append(card);
  }
}

function renderRank() {
  const metric = byID("rank-metric").value;
  const rank = Object.entries(samples).filter(([, row]) => row.visits)
    .sort((a,b) => b[1][metric] - a[1][metric] || label(a[0]).localeCompare(label(b[0]), "pt-BR")).slice(0, 5);
  const max = Math.max(1, ...rank.map(([,row]) => row[metric]));
  const container = el("div", "rank");
  for (const [id, row] of rank) {
    const button = action("", () => { jump("map"); selectScreen(id, true); });
    const meter = el("progress");
    meter.max = max;
    meter.value = row[metric];
    meter.setAttribute("aria-hidden", "true");
    button.append(el("span", "", label(id)), meter, el("span", "count", metric === "time" ? duration(row.time) : fmt(row.visits)));
    container.append(button);
  }
  byID("rank").replaceChildren(rank.length ? container : el("p", "blank", "Nenhuma visita no período selecionado."));
}

function renderSeries() {
  const metric = byID("series-layer").value;
  const total = data.daily.reduce((sum, row) => sum + row[metric], 0);
  const wording = {visits: "visitas", faults: "falhas de operação", stalls: "congelamentos"};
  byID("activity-detail").textContent = fmt(total) + " " + wording[metric] + " no período";
  if (!total) {
    byID("series").replaceChildren(el("p", "blank", "Nenhum registro para esta métrica."));
    return;
  }
  const chart = el("div", "chart");
  chart.dataset.series = metric;
  chart.style.gridTemplateColumns = "repeat(" + data.daily.length + ", minmax(0, 1fr))";
  const max = Math.max(1, ...data.daily.map(row => row[metric]));
  const summary = [];
  for (const row of data.daily) {
    const day = dateLabel.format(new Date(row.day + "T12:00:00Z"));
    const info = day + " · " + fmt(row[metric]) + " " + wording[metric];
    const slot = el("div");
    slot.title = info;
    const bar = el("span", "bar");
    bar.style.height = row[metric] / max * 100 + "%";
    slot.append(bar);
    chart.append(slot);
    summary.push(info);
  }
  chart.setAttribute("role", "img");
  chart.setAttribute("aria-label", summary.join(". "));
  const axis = el("div", "axis");
  for (const row of (data.daily.length === 1 ? [data.daily[0]] : [data.daily[0], data.daily.at(-1)])) {
    axis.append(el("span", "", dateLabel.format(new Date(row.day + "T12:00:00Z"))));
  }
  byID("series").replaceChildren(chart, axis);
}

function heat(id) {
  const row = samples[id] ?? blank;
  if (state.layer === "faults") {
    if (!row.attempts) return ["none", "Sem operações"];
    return [row.failed ? "bad" : "good", fmt(row.failed) + "/" + fmt(row.attempts) + " falhas"];
  }
  if (state.layer === "stalls") {
    return row.stalls ? ["some", fmt(row.stalls) + (row.stalls === 1 ? " evento" : " eventos")] : ["none", "Sem registros"];
  }
  if (state.layer === "latency") {
    const ms = data.successfulLatency[id];
    if (ms == null) return ["none", "Sem latência"];
    return [ms < 1000 ? "good" : ms < 3000 ? "medium" : "bad", duration(ms) + " · p95"];
  }
  if (!row.visits) return ["none", "Sem visitas"];
  const relative = row.visits / maxVisits;
  return [relative <= .25 ? "low" : relative <= .6 ? "medium" : "high", fmt(row.visits) + (row.visits === 1 ? " visita" : " visitas")];
}

const nodes = [];
function screenNode(id, kind) {
  const button = action("", () => selectScreen(id, true), kind);
  const content = el("span", "node-label", label(id));
  const metric = el("small");
  content.append(metric);
  button.append(el("i", "dot"), content);
  const node = { id, button, metric };
  paintNode(node);
  return node;
}

function paintNode(node) {
  const [level, value] = heat(node.id);
  node.button.dataset.level = level;
  node.button.setAttribute("aria-current", String(state.screen === node.id));
  node.metric.textContent = value;
}

function setPressed(container, selected) {
  [...container.children].forEach((button, index) => button.setAttribute("aria-pressed", String(index === selected)));
}

function renderFlow() {
  const journey = topology.journeys[state.journey];
  const flow = el("div", "flow");
  flow.setAttribute("aria-label", journey.title);
  journey.steps.forEach((id, index) => {
    if (index) {
      const origin = journey.steps[index - 1];
      const measured = samples[origin]?.outgoing.find(edge => edge.screen === id);
      const connector = el("span", "arrow");
      const arrow = el("span", "", "→");
      arrow.setAttribute("aria-hidden", "true");
      const count = el("small", "", measured ? fmt(measured.count) : "—");
      count.setAttribute("aria-label", measured ? fmt(measured.count) + " passagens medidas" : "Sem passagens medidas");
      connector.title = measured ? count.getAttribute("aria-label") : "Rota disponível, sem passagens medidas";
      connector.append(arrow, count);
      flow.append(connector);
    }
    flow.append(screenNode(id, "screen-node").button);
  });
  byID("flow").replaceChildren(flow);
}

function initMap() {
  byID("map-coverage").textContent = fmt(names.length) + " telas mapeadas · " + fmt(data.totals.transitions) + (data.totals.transitions === 1 ? " transição medida" : " transições medidas");
  for (const group of groups) {
    const details = el("details", "screen-group");
    details.open = !matchMedia("(max-width: 600px)").matches || group.screens.includes(state.screen);
    const summary = el("summary", "", group.title);
    const grid = el("div", "screen-grid");
    const groupNodes = group.screens.map(id => screenNode(id, "screen-node"));
    groupNodes.forEach(node => { nodes.push(node); grid.append(node.button); });
    details.append(summary, grid);
    byID("atlas").append(details);
  }
  const layerKeys = Object.keys(layers);
  for (const [key, layer] of Object.entries(layers)) {
    byID("layers").append(action(layer.title, () => {
      state.layer = key;
      updateLayer();
    }));
  }
  topology.journeys.forEach((journey, index) => {
    byID("journeys").append(action(journey.title, () => {
      state.journey = index;
      setPressed(byID("journeys"), index);
      selectScreen(journey.steps[0], true);
    }));
  });
  byID("screen-search").addEventListener("input", event => {
    const normalize = value => value.toLowerCase().normalize("NFD").replace(/\p{Mark}/gu, "");
    const query = normalize(event.target.value.trim());
    for (const node of nodes) {
      node.button.hidden = !normalize(label(node.id) + " " + node.id).includes(query);
    }
    for (const group of byID("atlas").children) {
      group.hidden = !group.querySelector("button:not([hidden])");
      if (query && !group.hidden) group.open = true;
    }
    byID("no-match").hidden = nodes.some(node => !node.button.hidden);
  });
  const noMatch = el("p", "blank", "Nenhuma tela corresponde à busca.");
  noMatch.id = "no-match";
  noMatch.hidden = true;
  byID("atlas").after(noMatch);
  byID("back").addEventListener("click", () => {
    if (state.history.length) selectScreen(state.history.pop(), true, false);
  });
  ["Controles", "Operações", "Transições", "Congelamentos"].forEach((title, index) => {
    byID("evidence-tabs").append(action(title, () => { state.evidence = index; renderEvidence(); }));
  });

  function updateLayer() {
    setPressed(byID("layers"), layerKeys.indexOf(state.layer));
    const legend = layers[state.layer].legend.map(([level, description]) => {
      const item = el("span");
      item.dataset.level = level;
      item.append(el("i", "dot"), document.createTextNode(description));
      return item;
    });
    byID("legend").replaceChildren(...legend);
    if (state.layer === "visits") {
      byID("legend").append(el("span", "", "Uso relativo à tela mais visitada"));
    }
    nodes.forEach(paintNode);
    renderFlow();
  }
  setPressed(byID("journeys"), state.journey);
  updateLayer();
}

function selectScreen(id, focus = false, remember = true) {
  if (!Object.hasOwn(screenByID, id)) return;
  if (remember && state.screen !== id) state.history.push(state.screen);
  state.screen = id;
  const url = new URL(location.href);
  url.searchParams.set("screen", id);
  history.replaceState(null, "", url);
  byID("refresh").href = url.pathname + url.search + url.hash;
  nodes.forEach(paintNode);
  renderFlow();
  renderScreen();
  if (focus) {
    const title = byID("screen-title");
    title.focus({ preventScroll: true });
    if (title.getBoundingClientRect().top > innerHeight - 50 || title.getBoundingClientRect().top < 0) {
      title.scrollIntoView({ block: "start" });
    }
  }
}

function link(title, ids) {
  const container = el("div");
  container.append(el("h4", "links-title", title));
  const tray = el("div", "link-tray");
  for (const id of ids) tray.append(action(label(id), () => selectScreen(id, true)));
  container.append(tray);
  return container;
}

function renderScreen() {
  const id = state.screen;
  const [title, layout, landmarks, routes] = screenByID[id];
  const row = samples[id] ?? blank;
  byID("screen-title").textContent = title;
  byID("screen-context").textContent = groupName.get(id) + " · Simulação da navegação";
  byID("back").disabled = !state.history.length;

  const header = el("div", "phone-status");
  header.setAttribute("aria-hidden", "true");
  header.append(el("span", "", "iOS"), el("span", "phone-island"), el("span", "", "•••"));
  const body = el("div", "phone-body");
  body.append(el("h4", "", title));
  const sketch = el("div", "phone-layout " + layout);
  sketch.setAttribute("aria-hidden", "true");
  const shapes = {grid: 6, reader: 3, detail: 2, list: 0, form: 0};
  for (let i = 0; i < shapes[layout]; i++) sketch.append(el("i"));
  body.append(sketch);
  for (const landmark of landmarks) body.append(el("div", "phone-row", landmark));
  for (const destination of routes.slice(0, 2)) {
    body.append(action(label(destination) + " →", () => selectScreen(destination, true), "phone-row"));
  }
  const tabs = el("div", "phone-tabs");
  tabs.setAttribute("role", "group");
  tabs.setAttribute("aria-label", "Abas do simulador");
  for (const tab of topology.tabs) {
    const button = action(page[tab], () => selectScreen(tab, true));
    button.setAttribute("aria-current", String(id === tab));
    tabs.append(button);
  }
  byID("phone").replaceChildren(header, body, ...(topology.tabs.includes(id) ? [tabs] : []));
  const metrics = [
    ["Visitas", row.visits ? fmt(row.visits) : "—"],
    ["Tempo na tela · p50", duration(row.visit.p50)],
    ["Tempo na tela · p95", duration(row.visit.p95)],
    ["Tempo total na tela", duration(row.time)],
    ["Operação · p95", duration(data.successfulLatency[id])],
    ["Congelamentos", row.stalls ? fmt(row.stalls) : "—"],
  ];
  byID("screen-kpis").replaceChildren(...metrics.map(([name, value]) => {
    const card = el("div");
    card.append(el("strong", "", value), el("span", "", name));
    return card;
  }));
  byID("links").replaceChildren(routes.length ? link("Destinos disponíveis", routes)
    : el("p", "blank", "Use Voltar ou selecione outra tela no mapa."));
  byID("details-link").setAttribute("aria-label", "Ver dados de " + title);
  renderEvidence();
}

function renderEvidence() {
  setPressed(byID("evidence-tabs"), state.evidence);
  const row = samples[state.screen] ?? blank;
  const title = label(state.screen);
  const contexts = [
    "Uso dos controles exibidos e tempo até o primeiro toque.",
    "Resultados e tempos das operações instrumentadas nesta tela.",
    "Passagens observadas entre telas no período filtrado.",
    "Sondas recuperadas com 1 s ou mais de espera na fila principal e com a mesma tela ativa.",
  ];
  byID("evidence-title").textContent = title + " · " + ["Controles", "Operações", "Transições", "Congelamentos"][state.evidence];
  byID("evidence-context").textContent = contexts[state.evidence];
  const target = byID("evidence");
  switch (state.evidence) {
    case 0: {
      const rate = control => control.shown ? control.usedAfterExposure / control.shown : Infinity;
      const ordered = [...row.controls].sort((a,b) => rate(a) - rate(b) || b.shown - a.shown || a.name.localeCompare(b.name));
      dataTable(target, ["Controle", "Exposições", "Visitas com ação", "Acionamentos", "Uso após exposição", "Primeiro toque · p50", "p95"],
        ordered.map(c => [humanize(c.name), c.shown ? fmt(c.shown) : "—", fmt(c.engaged), fmt(c.taps),
          Number.isFinite(rate(c)) ? chip(percentage.format(rate(c)), rate(c) <= .25 ? "low" : rate(c) <= .6 ? "medium" : "good") : "—",
          duration(c.p50), duration(c.p95)]),
        "Nenhum controle registrado nesta tela no período.");
      break;
    }
    case 1:
      dataTable(target, ["Operação", "Resultado", "Amostras", "Mediana", "p95"],
        [...row.operations].sort((a,b) => (a.result === "success") - (b.result === "success") || b.count - a.count)
          .map(o => [humanize(o.name), results[o.result] ?? o.result, fmt(o.count), duration(o.p50), duration(o.p95)]),
        "Nenhuma operação registrada nesta tela no período.");
      break;
    case 2: {
      const edges = [
        ...row.incoming.map(edge => ({ ...edge, direction: "Chegada de" })),
        ...row.outgoing.map(edge => ({ ...edge, direction: "Saída para" })),
      ].sort((a,b) => b.count - a.count);
      dataTable(target, ["Sentido", "Tela", "Ocorrências"], edges.map(edge => [
        edge.direction, action(label(edge.screen), () => selectScreen(edge.screen, true), "subtle"), fmt(edge.count)
      ]), "Nenhuma transição medida nesta tela no período.");
      break;
    }
    case 3:
      dataTable(target, ["Eventos", "Mediana", "p95"], row.stalls ? [[fmt(row.stalls), duration(row.stall.p50), duration(row.stall.p95)]] : [],
        "Sem registros de congelamento com tela associada.");
      break;
  }
}

if (data.unassignedOperations.length) {
  byID("unassigned").hidden = false;
  dataTable(byID("unassigned-table"), ["Operação", "Resultado", "Amostras", "Mediana", "p95"],
    data.unassignedOperations.map(o => [humanize(o.name), results[o.result] ?? o.result, fmt(o.count), duration(o.p50), duration(o.p95)]));
}
overview();
renderRank();
byID("rank-metric").addEventListener("change", renderRank);
renderSeries();
byID("series-layer").addEventListener("change", renderSeries);
initMap();
renderScreen();
dataTable(byID("system"), ["Sinal", "Amostras", "Mediana", "p95"], data.system.map(row => [
  systemNames[row.name] ?? humanize(row.name), fmt(row.count), duration(row.p50), duration(row.p95)
]), "Nenhum diagnóstico geral do iOS no período.");
