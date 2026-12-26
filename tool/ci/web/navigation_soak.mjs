import { setTimeout as delay } from 'node:timers/promises';

export const navigationViewport = { width: 480, height: 820 };
const navigationY = 780;
const destinations = [
  { view: 'Plan', x: 180, role: 'heading', name: 'Plan' },
  { view: 'Progress', x: 300, role: 'heading', name: 'Progress' },
  { view: 'More', x: 420, role: 'textbox', name: 'Find a feature' },
  { view: 'Today', x: 60, role: 'button', name: 'Add task' },
];

export async function measureNavigation(context, page, errors, { cycles, cyclePeriodMs, summarize }) {
  const warmupCycles = 2;
  const sampleEveryCycles = 5;
  const pageSession = await context.newCDPSession(page);
  const browserSession = await context.browser().newBrowserCDPSession();
  const markers = destinations.map(destination => ({
    ...destination,
    locator: page.getByRole(destination.role, { name: destination.name, exact: true }),
  }));
  let measuredStartedAt;
  let completedCycles = 0;
  let completedTransitions = 0;
  let currentView;

  async function resourcesAt(cycle, forcedGc = false) {
    if (forcedGc) await pageSession.send('HeapProfiler.collectGarbage');
    const { metrics } = await pageSession.send('Performance.getMetrics');
    const values = Object.fromEntries(metrics.map(({ name, value }) => [name, value]));
    const { processInfo } = await browserSession.send('SystemInfo.getProcessInfo');
    const browserProcessesCpuMs = {};
    for (const { type, cpuTime } of processInfo) {
      browserProcessesCpuMs[type] = (browserProcessesCpuMs[type] ?? 0) + Math.round(cpuTime * 1000);
    }
    return {
      cycle, forcedGc, browserProcessesCpuMs,
      usedJSHeapBytes: values.JSHeapUsedSize, heapCapacityBytes: values.JSHeapTotalSize,
      domNodes: values.Nodes, rendererTaskMs: Math.round(values.TaskDuration * 1000),
      rendererScriptMs: Math.round(values.ScriptDuration * 1000),
    };
  }

  async function runCycle() {
    const samples = {};
    for (const { view, x, locator } of markers) {
      currentView = view;
      if (await locator.isVisible()) throw new Error(`The current screen already shows ${view}.`);
      const start = performance.now();
      await page.mouse.click(x, navigationY);
      await page.mouse.move(1, 1);
      await locator.waitFor({ state: 'visible', timeout: 10000 });
      samples[`${view.toLowerCase()}Ms`] = Number((performance.now() - start).toFixed(2));
      if (measuredStartedAt !== undefined) completedTransitions++;
    }
    if (errors.length) throw new Error(`Browser reported application errors (${errors.join(', ')})`);
    return samples;
  }

  try {
    await pageSession.send('Performance.enable', { timeDomain: 'timeTicks' });
    for (let cycle = 0; cycle < warmupCycles; cycle++) await runCycle();
    const samples = [];
    const resources = [await resourcesAt(0, true)];
    measuredStartedAt = performance.now();
    for (let cycle = 1; cycle <= cycles; cycle++) {
      const cycleStarted = performance.now();
      samples.push(await runCycle());
      completedCycles++;
      if (cycle % sampleEveryCycles === 0 || cycle === cycles) resources.push(await resourcesAt(cycle));
      if (cycle < cycles) await delay(Math.max(0, cyclePeriodMs - (performance.now() - cycleStarted)));
    }
    const elapsedMs = Math.round(performance.now() - measuredStartedAt);
    await delay(750);
    const finalAfterGc = await resourcesAt(cycles, true);
    if (errors.length) throw new Error(`Browser reported application errors (${errors.join(', ')})`);
    return {
      viewport: navigationViewport, navigationY, destinations, warmupCycles, cycles,
      transitions: completedTransitions, cyclePeriodMs, elapsedMs, sampleEveryCycles,
      browserApplicationErrors: errors.length, samples, summary: summarize(samples),
      resources, finalAfterGc, peakSampledJSHeapBytes: Math.max(...resources.map(row => row.usedJSHeapBytes)),
      rendererTaskMs: resources.at(-1).rendererTaskMs - resources[0].rendererTaskMs,
      rendererScriptMs: resources.at(-1).rendererScriptMs - resources[0].rendererScriptMs,
    };
  } catch (error) {
    const progress = measuredStartedAt === undefined
      ? 'before measured cycles began'
      : `after ${completedCycles} of ${cycles} cycles and ${completedTransitions} verified transitions ` +
        `over ${Math.round(performance.now() - measuredStartedAt)} ms`;
    throw new Error(`Navigation soak failed ${progress}. Last navigation target: ${currentView ?? 'none'}.`, {
      cause: error,
    });
  } finally {
    await Promise.allSettled([pageSession.detach(), browserSession.detach()]);
  }
}
