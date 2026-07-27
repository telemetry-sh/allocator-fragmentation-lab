const form = document.querySelector("#controls");
const runButton = document.querySelector("#run-button");
const strategyGrid = document.querySelector("#strategy-grid");
const chartTabs = document.querySelector("#chart-tabs");
const canvas = document.querySelector("#timeline-chart");
const traceBody = document.querySelector("#trace-body");

let response = null;
let selectedPolicy = "mixed_lifetime_heap";
let requestSequence = 0;
let debounceTimer = null;

const outputFormats = {
  worker_processes: (value) => value,
  requests_per_second: (value) => value,
  allocations_per_request: (value) => value,
  small_allocation_bytes: (value) => `${value} B`,
  large_allocation_kib: (value) => `${value} KiB`,
  large_allocation_percent: (value) => `${value}%`,
  short_lived_percent: (value) => `${value}%`,
  long_lived_seconds: (value) => `${value} sec`,
  worker_rss_limit_mib: (value) => `${value} MiB`,
  cold_start_ms: (value) => `${value} ms`,
  run_seconds: (value) => `${value} sec`,
};

function escapeHtml(value) {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function compact(value) {
  return new Intl.NumberFormat("en-US", {
    notation: "compact",
    maximumFractionDigits: 1,
  }).format(value);
}

function mib(value) {
  if (value >= 1024) return `${(value / 1024).toFixed(1)} GiB`;
  return `${value.toFixed(1)} MiB`;
}

function updateOutputs() {
  for (const input of form.elements) {
    if (!(input instanceof HTMLInputElement) || input.type === "hidden") continue;
    const output = form.querySelector(`[data-for="${input.name}"]`);
    if (!output) continue;
    output.value = (outputFormats[input.name] || ((value) => value))(Number(input.value));
  }
}

function queryString() {
  return new URLSearchParams(new FormData(form)).toString();
}

async function replay() {
  const sequence = ++requestSequence;
  runButton.disabled = true;
  runButton.classList.add("running");
  try {
    const result = await fetch(`/api/simulate?${queryString()}`);
    if (!result.ok) throw new Error(`simulation failed (${result.status})`);
    const data = await result.json();
    if (sequence !== requestSequence) return;
    response = data;
    if (!response.strategies.some((item) => item.policy === selectedPolicy)) {
      selectedPolicy = response.strategies[0].policy;
    }
    render();
  } catch (error) {
    strategyGrid.innerHTML = `<div class="error">${escapeHtml(error.message)}. Try replaying the cohort.</div>`;
  } finally {
    if (sequence === requestSequence) {
      runButton.disabled = false;
      runButton.classList.remove("running");
    }
  }
}

function strategyCard(strategy) {
  const metrics = strategy.metrics;
  const selected = strategy.policy === selectedPolicy;
  const budget = response.config.workerProcesses * response.config.workerRssLimitMiB;
  return `
    <article class="strategy-card ${selected ? "selected" : ""}" style="--strategy:${escapeHtml(strategy.color)}">
      <div class="card-top">
        <span>${escapeHtml(strategy.kicker)}</span>
        ${strategy.recommended ? "<b>LIFETIME DEFAULT</b>" : ""}
      </div>
      <h3>${escapeHtml(strategy.name)}</h3>
      <p>${escapeHtml(strategy.description)}</p>
      <div class="primary-metric">
        <strong>${mib(metrics.peakRssMiB)}</strong>
        <span>peak resident set · ${metrics.peakRssMiB > budget ? "OVER" : "WITHIN"} ${mib(budget)} budget</span>
        <i><em style="width:${Math.min(100, Math.max(2, metrics.peakRssMiB / Math.max(budget, metrics.peakRssMiB) * 100))}%"></em></i>
      </div>
      <dl>
        <div><dt>Peak live heap</dt><dd>${mib(metrics.peakLiveMiB)}</dd></div>
        <div><dt>RSS / live</dt><dd>${metrics.peakRssToLiveRatio.toFixed(1)}×</dd></div>
        <div><dt>Peak fragmentation</dt><dd>${metrics.peakFragmentationPercent.toFixed(1)}%</dd></div>
        <div><dt>Page reuse</dt><dd>${metrics.pageReusePercent.toFixed(1)}%</dd></div>
        <div><dt>Allocation p99</dt><dd>${metrics.allocationP99Us.toFixed(1)} µs</dd></div>
        <div><dt>Recycles / impact</dt><dd>${metrics.workerRecycles} / ${compact(metrics.impactedRequests)} req</dd></div>
      </dl>
      <p class="tradeoff">${escapeHtml(strategy.tradeoff)}</p>
      <button type="button" data-policy="${escapeHtml(strategy.policy)}">
        ${selected ? "INSPECTING TRACE" : "INSPECT THIS POLICY"}
      </button>
    </article>`;
}

function renderCards() {
  strategyGrid.innerHTML = response.strategies.map(strategyCard).join("");
  strategyGrid.querySelectorAll("[data-policy]").forEach((button) => {
    button.addEventListener("click", () => {
      selectedPolicy = button.dataset.policy;
      render();
      document.querySelector(".timeline-panel").scrollIntoView({ behavior: "smooth", block: "start" });
    });
  });
}

function renderSummary() {
  const mixed = response.strategies.find((item) => item.policy === "mixed_lifetime_heap");
  const arenas = response.strategies.find((item) => item.policy === "request_arenas");
  document.querySelector("#hero-live").textContent = mib(mixed.metrics.peakLiveMiB);
  document.querySelector("#hero-rss").textContent = mib(mixed.metrics.peakRssMiB);
  document.querySelector("#hero-ratio").textContent = `${mixed.metrics.peakRssToLiveRatio.toFixed(1)}×`;
  document.querySelector("#memory-total").textContent = mib(mixed.metrics.peakRssMiB);
  document.querySelector("#mixed-gap").textContent =
    mib(mixed.metrics.peakRssMiB - mixed.metrics.peakLiveMiB);
  document.querySelector("#arena-reduction").textContent =
    `${(100 * (1 - arenas.metrics.peakRssMiB / mixed.metrics.peakRssMiB)).toFixed(0)}%`;
}

function renderTabs() {
  chartTabs.innerHTML = response.strategies.map((strategy) => `
    <button
      type="button"
      role="tab"
      aria-selected="${strategy.policy === selectedPolicy}"
      class="${strategy.policy === selectedPolicy ? "active" : ""}"
      data-tab="${escapeHtml(strategy.policy)}"
      style="--strategy:${escapeHtml(strategy.color)}"
    >${escapeHtml(strategy.name)}</button>
  `).join("");
  chartTabs.querySelectorAll("[data-tab]").forEach((button) => {
    button.addEventListener("click", () => {
      selectedPolicy = button.dataset.tab;
      render();
    });
  });
}

function selectedStrategy() {
  return response.strategies.find((strategy) => strategy.policy === selectedPolicy);
}

function drawChart() {
  const strategy = selectedStrategy();
  const points = strategy.timeline;
  const bounds = canvas.getBoundingClientRect();
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const width = Math.max(320, Math.floor(bounds.width));
  const height = Math.max(270, Math.floor(bounds.height));
  canvas.width = width * dpr;
  canvas.height = height * dpr;
  const context = canvas.getContext("2d");
  context.scale(dpr, dpr);
  context.clearRect(0, 0, width, height);

  const margin = { top: 25, right: 26, bottom: 40, left: 58 };
  const plotWidth = width - margin.left - margin.right;
  const plotHeight = height - margin.top - margin.bottom;
  const budget = response.config.workerProcesses * response.config.workerRssLimitMiB;
  const maximum = Math.max(...points.map((point) => point.rssMiB), budget, 1) * 1.08;

  context.font = "11px ui-monospace, SFMono-Regular, Menlo, monospace";
  context.textBaseline = "middle";
  for (let line = 0; line <= 4; line += 1) {
    const y = margin.top + (plotHeight * line) / 4;
    context.strokeStyle = "rgba(112, 100, 84, 0.17)";
    context.lineWidth = 1;
    context.beginPath();
    context.moveTo(margin.left, y);
    context.lineTo(width - margin.right, y);
    context.stroke();
    context.fillStyle = "#7d756b";
    context.textAlign = "right";
    context.fillText(`${(maximum * (1 - line / 4)).toFixed(0)}M`, margin.left - 10, y);
  }

  const budgetY = margin.top + plotHeight - (budget / maximum) * plotHeight;
  context.setLineDash([5, 5]);
  context.strokeStyle = "#d9982d";
  context.beginPath();
  context.moveTo(margin.left, budgetY);
  context.lineTo(width - margin.right, budgetY);
  context.stroke();
  context.setLineDash([]);

  const xFor = (index) => margin.left + (index / Math.max(1, points.length - 1)) * plotWidth;
  const yFor = (value) => margin.top + plotHeight - (value / maximum) * plotHeight;

  context.beginPath();
  points.forEach((point, index) => {
    const x = xFor(index);
    const y = yFor(point.liveMiB);
    if (index === 0) context.moveTo(x, y);
    else context.lineTo(x, y);
  });
  context.lineTo(xFor(points.length - 1), margin.top + plotHeight);
  context.lineTo(margin.left, margin.top + plotHeight);
  context.closePath();
  context.fillStyle = "rgba(67, 181, 135, 0.18)";
  context.fill();

  context.strokeStyle = "#43b587";
  context.lineWidth = 2;
  context.beginPath();
  points.forEach((point, index) => {
    const x = xFor(index);
    const y = yFor(point.liveMiB);
    if (index === 0) context.moveTo(x, y);
    else context.lineTo(x, y);
  });
  context.stroke();

  context.strokeStyle = strategy.color;
  context.lineWidth = 2.6;
  context.beginPath();
  points.forEach((point, index) => {
    const x = xFor(index);
    const y = yFor(point.rssMiB);
    if (index === 0) context.moveTo(x, y);
    else context.lineTo(x, y);
  });
  context.stroke();

  points.forEach((point, index) => {
    if (point.returnedMiB <= 0.5) return;
    const heightValue = Math.min(18, point.returnedMiB / 2);
    context.fillStyle = "rgba(94, 120, 255, 0.42)";
    context.fillRect(xFor(index) - 1, margin.top + plotHeight - heightValue, 2, heightValue);
    if (point.coldStarts > 0) {
      context.fillStyle = "#d9982d";
      context.beginPath();
      context.arc(xFor(index), yFor(point.rssMiB), 4.5, 0, Math.PI * 2);
      context.fill();
    }
  });

  context.fillStyle = "#7d756b";
  context.textAlign = "center";
  context.textBaseline = "top";
  [1, Math.ceil(points.length / 2), points.length].forEach((second) => {
    context.fillText(`${second}s`, xFor(second - 1), height - margin.bottom + 13);
  });

  document.querySelector("#chart-caption").textContent =
    `${strategy.name}: ${mib(strategy.metrics.peakLiveMiB)} live versus `
    + `${mib(strategy.metrics.peakRssMiB)} RSS; ${mib(strategy.metrics.returnedMiB)} `
    + `returned and ${strategy.metrics.workerRecycles} worker recycle(s).`;
}

function renderTrace() {
  const strategy = selectedStrategy();
  document.querySelector("#trace-count").textContent =
    `${strategy.events.length} MODELED EVENTS · ${strategy.name.toUpperCase()}`;
  traceBody.innerHTML = strategy.events.map((event) => `
    <tr>
      <td><b>+${event.timestampMs} ms</b><small>${escapeHtml(event.action)}</small></td>
      <td><code>worker_${String(event.workerId).padStart(2, "0")}</code></td>
      <td><code>${escapeHtml(event.allocatorArena)}</code></td>
      <td><code>${escapeHtml(event.sizeClass)}</code></td>
      <td>${compact(event.allocatedKiB)} / ${compact(event.freedKiB)} KiB</td>
      <td>${event.liveMiB.toFixed(1)} / <b class="rss-value">${event.residentMiB.toFixed(1)} MiB</b></td>
      <td>${event.retainedMiB.toFixed(1)} MiB</td>
      <td>${event.reclaimableMiB.toFixed(1)} MiB</td>
      <td>${event.allocationLatencyUs.toFixed(1)} µs</td>
      <td><span class="lifecycle ${event.recycleReason ? "restart" : ""}">${event.recycleReason ? "RSS RECYCLE" : "STABLE"}</span></td>
    </tr>
  `).join("");
}

function render() {
  renderSummary();
  renderCards();
  renderTabs();
  drawChart();
  renderTrace();
}

form.addEventListener("input", () => {
  updateOutputs();
  clearTimeout(debounceTimer);
  debounceTimer = setTimeout(replay, 180);
});
form.addEventListener("submit", (event) => {
  event.preventDefault();
  replay();
});
runButton.addEventListener("click", replay);
window.addEventListener("keydown", (event) => {
  if ((event.metaKey || event.ctrlKey) && event.key === "Enter") replay();
});
window.addEventListener("resize", () => {
  if (response) drawChart();
});

updateOutputs();
replay();
