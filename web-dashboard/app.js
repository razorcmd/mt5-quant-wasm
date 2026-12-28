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
