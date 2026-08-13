export class AnalysisWorkerPool {
  constructor(size = Math.max(1, Math.min(4, globalThis.navigator?.hardwareConcurrency || 1)), workerUrl = "./analysis-worker.js") {
    this.workers = Array.from({ length: size }, () => new Worker(workerUrl, { type: "module" })); this.nextJob = 1; this.jobs = new Map();
  }
  run({ operation, payloads, seed = 0, wasmUrl = "cardlab.wasm", onProgress = () => {} }) {
    if (!payloads.length) throw new Error("At least one payload is required");
    const jobId = this.nextJob++; const active = Math.min(this.workers.length, payloads.length);
    const partitions = Array.from({ length: active }, () => []); payloads.forEach((item, i) => partitions[i % active].push(item));
    const results = Array(active); let remaining = active, completed = 0, settled = false;
    const promise = new Promise((resolve, reject) => {
      const finish = (fn, value) => { if (settled) return; settled = true; this.jobs.delete(jobId); fn(value); };
      const cleanup = [];
      this.jobs.set(jobId, { cancel: () => { this.workers.slice(0, active).forEach(w => w.postMessage({ type: "cancel", jobId })); cleanup.forEach(fn => fn()); finish(reject, new DOMException("Job cancelled", "AbortError")); } });
      this.workers.slice(0, active).forEach((worker, workerIndex) => {
        const handler = ({ data }) => {
          if (data.jobId !== jobId) return;
          if (data.type === "progress") onProgress(++completed, payloads.length);
          if (data.type === "complete") { results[workerIndex] = data.results; worker.removeEventListener("message", handler); if (--remaining === 0) finish(resolve, results.flat()); }
          if (data.type === "error") { this.workers.slice(0, active).forEach(w => w.postMessage({ type: "cancel", jobId })); cleanup.forEach(fn => fn()); finish(reject, new Error(data.error)); }
        };
        cleanup.push(() => worker.removeEventListener("message", handler)); worker.addEventListener("message", handler);
        worker.postMessage({ type: "run", jobId, wasmUrl, seed, operation, payloads: partitions[workerIndex] });
      });
    });
    return { jobId, promise, cancel: () => this.cancel(jobId) };
  }
  cancel(jobId) { this.jobs.get(jobId)?.cancel(); }
  destroy() { for (const jobId of [...this.jobs.keys()]) this.cancel(jobId); this.workers.forEach(worker => worker.terminate()); }
}
