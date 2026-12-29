"use strict";

const form = document.querySelector("#metrics-form");
const status = document.querySelector("#engine-status");
let engine;

function showNumber(id, value, suffix = "") {
  document.querySelector(id).textContent = Number.isFinite(value)
    ? `${value.toFixed(4)}${suffix}`
    : "Invalid input";
}

function showProbability(id, value) {
  document.querySelector(id).textContent = Number.isFinite(value)
    ? `${(value * 100).toFixed(2)}%`
    : "Invalid input";
}

function calculate() {
  if (!engine) return;
  const data = new FormData(form);
  const p = Number(data.get("winProbability"));
  const avgWin = Number(data.get("averageWin"));
  const avgLoss = Number(data.get("averageLoss"));
  const fraction = Number(data.get("kellyFraction"));
  const initialUnits = Number(data.get("initialUnits"));
  const targetUnits = Number(data.get("targetUnits"));

  showNumber("#expectancy", engine.quant_expectancy_r(p, avgWin, avgLoss));
  const payoffRatio = avgLoss > 0 ? avgWin / avgLoss : Number.NaN;
  showProbability("#kelly", engine.quant_fractional_kelly(p, payoffRatio, fraction));
  showProbability("#ruin", engine.quant_risk_of_ruin_equal_units(p, initialUnits, targetUnits));
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  if (!form.reportValidity()) return;
  calculate();
});

async function loadEngine() {
  try {
    const response = await fetch("./quant_engine.wasm");
    if (!response.ok) throw new Error(`HTTP ${response.status}`);
    const { instance } = await WebAssembly.instantiate(await response.arrayBuffer());
    engine = instance.exports;
    status.textContent = "WebAssembly engine ready. Outputs are mathematical estimates, not trading signals.";
    calculate();
  } catch (error) {
    status.textContent = `WebAssembly engine unavailable: ${error.message}. Build and serve the module to enable calculations.`;
  }
}

loadEngine();
const csvInput = document.querySelector("#csv-file");
const csvStatus = document.querySelector("#csv-status");
const csvSummary = document.querySelector("#csv-summary");
const chartCanvas = document.querySelector("#quant-chart");

function runKalman1D(prices, q = 0.01, r = 1.0) {
  let est = prices[0];
  let cov = 1.0;
  return prices.map((p) => {
    const predCov = cov + q;
    const gain = predCov / (predCov + r);
    est = est + gain * (p - est);
    cov = (1.0 - gain) * predCov;
    return est;
  });
}

function drawChart(prices, kalman) {
  const ctx = chartCanvas.getContext("2d");
  const w = chartCanvas.width;
  const h = chartCanvas.height;
  ctx.clearRect(0, 0, w, h);

  const sliceLen = Math.min(prices.length, 200);
  const pSlice = prices.slice(-sliceLen);
  const kSlice = kalman.slice(-sliceLen);
  const minVal = Math.min(...pSlice, ...kSlice);
  const maxVal = Math.max(...pSlice, ...kSlice);
  const range = maxVal - minVal || 1;

  const toX = (i) => (i / (sliceLen - 1)) * (w - 20) + 10;
  const toY = (v) => h - 15 - ((v - minVal) / range) * (h - 30);

  // Plot Close Price
  ctx.beginPath();
  ctx.strokeStyle = "#64748b";
  ctx.lineWidth = 1.5;
  pSlice.forEach((v, i) => (i === 0 ? ctx.moveTo(toX(i), toY(v)) : ctx.lineTo(toX(i), toY(v))));
  ctx.stroke();

  // Plot Kalman 1D
  ctx.beginPath();
  ctx.strokeStyle = "#0284c7";
  ctx.lineWidth = 2;
  kSlice.forEach((v, i) => (i === 0 ? ctx.moveTo(toX(i), toY(v)) : ctx.lineTo(toX(i), toY(v))));
  ctx.stroke();
}

if (csvInput) {
  csvInput.addEventListener("change", async (event) => {
    const file = event.target.files[0];
    if (!file) return;

    const text = await file.text();
    const lines = text.trim().split(/\r?\n/).slice(1); // skip header
    const closes = [];

    for (const line of lines) {
      const cols = line.split(/[\t,;]+/);
      // Format MT5 Bars standar: DATE, TIME, OPEN, HIGH, LOW, CLOSE
      const closeVal = Number(cols[5] ?? cols[4] ?? cols[1]);
      if (Number.isFinite(closeVal) && closeVal > 0) closes.push(closeVal);
    }

    if (closes.length < 50) {
      csvStatus.textContent = `Data terlalu sedikit (${closes.length} baris valid). Butuh minimal 50 bar.`;
      return;
    }

    const kalman = runKalman1D(closes, 0.01, 1.0);
    const window50 = closes.slice(-50);
    const mean = window50.reduce((a, b) => a + b, 0) / window50.length;
    const variance = window50.reduce((a, b) => a + (b - mean) ** 2, 0) / window50.length;
    const stdDev = Math.sqrt(variance);
    const lastPrice = closes[closes.length - 1];
    const lastKalman = kalman[kalman.length - 1];
    const prevKalman = kalman[kalman.length - 2];
    const zScore = engine ? engine.quant_z_score(lastPrice, mean, stdDev) : (lastPrice - mean) / stdDev;

    drawChart(closes, kalman);
    csvStatus.textContent = `Berhasil memuat ${closes.length} bar (menampilkan 200 bar terakhir). Abu = Close, Biru = Kalman 1D.`;
    csvSummary.textContent = `Last Close: ${lastPrice.toFixed(2)} | Kalman: ${lastKalman.toFixed(2)} | Slope: ${(lastKalman - prevKalman).toFixed(4)} | Z-Score(50): ${zScore.toFixed(3)}`;
  });
}