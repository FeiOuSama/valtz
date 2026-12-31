// Usage: node tools/magi2-bench-summary.mjs control.csv profile.csv [auto.csv]
// magi2-bench emits a numeric CSV with fixed, unquoted enum fields.
import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';

function median(values) {
  const a = [...values].sort((x, y) => x - y);
  assert(a.length, 'missing warm samples');
  return (a[(a.length - 1) >> 1] + a[a.length >> 1]) / 2;
}

function parse(path) {
  const [header, ...lines] = readFileSync(path, 'utf8').trim().split(/\r?\n/);
  const columns = header.split(',');
  assert.equal(new Set(columns).size, columns.length);
  return lines.map(line => {
    const cells = line.split(',');
    assert.equal(cells.length, columns.length, `bad column count: ${path}`);
    return Object.fromEntries(columns.map((k, i) => {
      const v = cells[i];
      if (['mode', 'plan', 'phase', 'scope', 'expert_kernel', 'sol_kernel', 'fusion', 'sched', 'projection_tier'].includes(k)) return [k, v];
      if (!v) return [k, null];
      assert(Number.isFinite(+v) && +v >= 0, `${path}: invalid ${k}`);
      return [k, +v];
    }));
  });
}

function summarize(path) {
  const data = parse(path);
  const runs = data.filter(r => r.scope === 'forward');
  const { mode, plan, layers, tokens } = runs[0];
  const kernel = runs[0].expert_kernel ?? 'unrecorded';
  const solKernel = runs[0].sol_kernel ?? 'unrecorded';
  const fusion = runs[0].fusion ?? 'unrecorded';
  const sched = runs[0].sched ?? 'unrecorded';
  const projection = runs[0].projection_tier ?? 'unrecorded';
  assert(['profile', 'control'].includes(mode) && ['fixed', 'auto'].includes(plan));
  assert(layers >= 1 && layers <= 6 && tokens > 0);
  const tracing = mode === 'profile';
  const cacheMask = runs[0].cache_mask ?? 0;
  const prefix = runs[0].dense_prefix_layers ?? 0;
  const cacheLayers = Array.from({length: layers}, (_, i) => i + 2).filter(i => cacheMask & (1 << i));
  assert.equal(cacheLayers.reduce((m,i) => m | (1 << i), 0), cacheMask);
  assert(cacheLayers.length <= 2);
  assert.equal(data.length, runs.length * (tracing ? layers + 1 : 1));
  for (const row of data) {
    assert.equal(row.expert_kernel ?? 'unrecorded', kernel);
    assert.equal(row.sol_kernel ?? 'unrecorded', solKernel);
    assert.equal(row.fusion ?? 'unrecorded', fusion);
    assert.equal(row.sched ?? 'unrecorded', sched);
    assert.equal(row.projection_tier ?? 'unrecorded', projection);
    assert(row.mode === mode && row.plan === plan && row.layers === layers && row.tokens === tokens);
    assert.equal(row.phase, row.pass === 1 ? 'first' : plan === 'auto' && row.pass === 2 ? 'tune' : 'warm');
  }
  for (const [i, r] of runs.entries()) {
    assert.equal(r.pass, i + 1);
    assert(r.wall_ms > 0 && r.samples > 0 && r.swap_peak_bytes >= r.swap_start_bytes);
    if (!tracing) continue;
    assert.equal(r.cache_mask ?? 0, cacheMask);
    assert.equal(r.dense_prefix_layers ?? 0, prefix);
    const rows = data.filter(x => x.scope === 'layer' && x.pass === r.pass);
    assert.deepEqual(rows.map(x => x.layer), Array.from({ length: layers }, (_, j) => j + 2));
    for (const k of ['valid_rows', 'tile32_rows', 'mma16_rows', 'read_bytes', 'load_requests',
      'cache_hits', 'sol_exact_blocks', 'sol_total_blocks']) {
      assert.equal(r[k], rows.reduce((sum, x) => sum + x[k], 0), `inconsistent ${k}`);
    }
    for (const x of [r, ...rows]) {
      assert(x.valid_rows === (x === r ? layers : 1) * tokens * 16 * 8);
      assert(x.tile32_rows >= x.mma16_rows && x.mma16_rows >= x.valid_rows);
      assert(x.sol_total_blocks > 0 && x.sol_exact_blocks <= x.sol_total_blocks);
      assert(x.dispatches >= x.buffers && x.buffers > 0 && x.gpu_union_ms <= r.wall_ms + 1);
      assert(Math.abs(x.main_gpu_ms + x.pack_gpu_ms - x.main_pack_overlap_ms - x.gpu_union_ms) < .01);
      assert(x.read_gpu_overlap_ms <= Math.min(x.read_union_ms, x.gpu_union_ms) + .01);
      assert(x.expert_wait_ms >= x.wait_outside_main_ms);
    }
    if (cacheMask && !r.cache_disabled) {
      assert.equal(r.cache_bytes_end, cacheLayers.length * (12 * 2**30 + 72 * 2**20), 'missing cache allocation');
      for (const x of rows) {
        const hit = Number(i > 0 && cacheLayers.includes(x.layer));
        assert.equal(x.cache_hits, hit, `wrong layer hit in ${path}`);
        assert.equal(x.load_requests, 1 - hit);
        if (hit) assert.equal(x.read_bytes + x.pack_gpu_ms + x.expert_wait_ms, 0);
      }
    }
    if (r.cache_disabled) assert.equal(r.cache_bytes_end, 0);
  }
  const warm = runs.filter(r => r.phase === 'warm');
  const med = fn => median(warm.map(fn));
  const peak = fn => Math.max(...runs.map(fn)) / 2**30;
  const result = {
    path, mode, plan, layers, tokens, expert_kernel: kernel, sol_kernel: solKernel, fusion, sched,
    projection_tier: projection,
    dense_prefix_layers: prefix, cache_layers: cacheLayers, passes_ms: runs.map(r => r.wall_ms),
    warm_samples: warm.length, warm_median_ms: med(r => r.wall_ms),
    warm_range_ms: [Math.min(...warm.map(r => r.wall_ms)), Math.max(...warm.map(r => r.wall_ms))],
    peak_process_GiB: peak(r => r.peak_process_bytes),
    min_available_GiB: Math.min(...runs.map(r => r.min_available_bytes)) / 2**30,
    max_pressure: Math.max(...runs.map(r => r.max_pressure)),
    swap_growth_GiB: peak(r => r.swap_peak_bytes - runs[0].swap_start_bytes),
    disk_read_GiB: med(r => r.disk_read_bytes / 2**30),
  };
  if (warm.length < 3) console.error(`${path}: fewer than 3 stable samples; diagnostic only`);
  if (tracing) {
    const sum = key => warm.reduce((n, r) => n + r[key], 0);
    const hits = sum('cache_hits');
    Object.assign(result, {
      cache_max_end_GiB: peak(r => r.cache_bytes_end ?? 0),
      cache_evictions: runs.at(-1).cache_evictions_total ?? 0,
      cache_disabled: runs.some(r => r.cache_disabled),
      expert_cache_hit_pct: 100 * hits / (hits + sum('load_requests')),
      logical_read_GiB: med(r => r.read_bytes / 2**30),
      tile32_padding_pct: 100 * (1 - sum('valid_rows') / sum('tile32_rows')),
      mma16_padding_pct: 100 * (1 - sum('valid_rows') / sum('mma16_rows')),
      // Gate, up and down each do 512*2048 multiply-accumulates per row.
      // This is a shape-based work estimate, not a hardware counter.
      expert_mma_GMAC: med(r => r.mma16_rows * 3 * 512 * 2048 / 1e9),
      exact_block_pct: 100 * sum('sol_exact_blocks') / sum('sol_total_blocks'),
      gpu_coverage_pct: 100 * sum('gpu_union_ms') / sum('wall_ms'),
      attention_ms: med(r => r.attention_prep_ms + (r.attention_dense_ms ?? 0) + r.sol_summary_ms + r.sol_route_ms +
        r.sol_approx_ms + r.sol_exact_ms + r.sol_merge_ms + r.attention_layout_ms),
      read_outside_gpu_ms: med(r => r.read_union_ms - r.read_gpu_overlap_ms),
      main_gap_ms: med(r => r.wall_ms - r.main_gpu_ms),
      medians: Object.fromEntries(Object.keys(runs[0]).filter(k => k.endsWith('_ms') ||
        ['chunk_tokens', 'buffers', 'dispatches', 'valid_rows', 'mma16_rows', 'sol_exact_blocks', 'sol_total_blocks'].includes(k))
        .map(k => [k, med(r => r[k])])),
      per_layer_wait_ms: Array.from({length: layers}, (_, j) => median(data
        .filter(r => r.phase === 'warm' && r.layer === j + 2).map(r => r.expert_wait_ms))),
    });
  }
  return result;
}

const paths = process.argv.slice(2);
assert(paths.length, 'Pass magi2-bench CSV file(s)');
const reports = paths.map(summarize);
for (const r of reports) {
  const peers = reports.filter(x => x.projection_tier === r.projection_tier && x.sched === r.sched);
  const c = peers.find(x => x.mode === 'control' && r.plan === x.plan && x.fusion === r.fusion &&
    x.sched === r.sched && x.expert_kernel === r.expert_kernel && x.sol_kernel === r.sol_kernel &&
    r.tokens === x.tokens && r.layers === x.layers && r.dense_prefix_layers === x.dense_prefix_layers && r.warm_samples === x.warm_samples);
  if (r.mode === 'profile' && !r.cache_layers.length && c) r.wall_delta_pct = 100 * (r.warm_median_ms / c.warm_median_ms - 1);
  const base = peers.find(x => x.mode === 'profile' && !x.cache_layers.length && x.fusion === r.fusion &&
    x.expert_kernel === r.expert_kernel && x.sol_kernel === r.sol_kernel &&
    x.plan === r.plan && x.tokens === r.tokens && x.layers === r.layers && x.dense_prefix_layers === r.dense_prefix_layers &&
    x.warm_samples === r.warm_samples && x.medians.chunk_tokens === r.medians?.chunk_tokens);
  if (base && r.cache_layers.length && !r.cache_disabled) {
    r.cache_saved_ms = base.warm_median_ms - r.warm_median_ms;
    r.cache_saved_pct = 100 * r.cache_saved_ms / base.warm_median_ms;
    r.warm_ranges_overlap = Math.max(base.warm_range_ms[0], r.warm_range_ms[0]) <=
      Math.min(base.warm_range_ms[1], r.warm_range_ms[1]);
    r.disk_read_saved_GiB = base.disk_read_GiB - r.disk_read_GiB;
    r.peak_increase_GiB = r.peak_process_GiB - base.peak_process_GiB;
  }
  if (r.mode === 'profile' && !r.cache_layers.length && !['base','unrecorded'].includes(r.expert_kernel)) {
    const ref = peers.find(x => x.mode === 'profile' && !x.cache_layers.length &&
      x.expert_kernel === 'base' && x.sol_kernel === r.sol_kernel && x.fusion === r.fusion && x.plan === r.plan && x.tokens === r.tokens &&
      x.layers === r.layers && x.dense_prefix_layers === r.dense_prefix_layers &&
      x.warm_samples === r.warm_samples && x.medians.chunk_tokens === r.medians.chunk_tokens &&
      x.medians.mma16_rows === r.medians.mma16_rows);
    if (ref) {
      r.kernel_reference = ref.path;
      r.expert_saved_pct = 100 * (1 - r.medians.expert_mma_ms / ref.medians.expert_mma_ms);
      r.wall_saved_pct = 100 * (1 - r.warm_median_ms / ref.warm_median_ms);
    }
  }
  if (r.mode === 'profile' && !r.cache_layers.length && !['base','unrecorded'].includes(r.sol_kernel)) {
    const ref = peers.find(x => x.mode === 'profile' && !x.cache_layers.length &&
      x.sol_kernel === 'base' && x.expert_kernel === r.expert_kernel && x.fusion === r.fusion &&
      ('attention_dense_ms' in x.medians) === ('attention_dense_ms' in r.medians) &&
      x.plan === r.plan && x.tokens === r.tokens && x.layers === r.layers &&
      x.dense_prefix_layers === r.dense_prefix_layers && x.warm_samples === r.warm_samples &&
      ['chunk_tokens','sol_exact_blocks','sol_total_blocks','mma16_rows'].every(k => x.medians[k] === r.medians[k]));
    if (ref && ref.attention_ms > 0) {
      r.sol_reference = ref.path;
      r.attention_saved_pct = 100 * (1 - r.attention_ms / ref.attention_ms);
      r.sol_wall_saved_pct = 100 * (1 - r.warm_median_ms / ref.warm_median_ms);
    }
  }
  if (r.mode === 'profile' && !r.cache_layers.length && !['base','unrecorded'].includes(r.fusion)) {
    const ref = peers.find(x => x.mode === 'profile' && !x.cache_layers.length && x.fusion === 'base' &&
      x.sched === r.sched && x.sol_kernel === r.sol_kernel && x.expert_kernel === r.expert_kernel &&
      x.plan === r.plan && x.tokens === r.tokens && x.layers === r.layers &&
      x.dense_prefix_layers === r.dense_prefix_layers && x.warm_samples === r.warm_samples &&
      ['chunk_tokens','sol_exact_blocks','sol_total_blocks','mma16_rows'].every(k => x.medians[k] === r.medians[k]));
    if (ref) {
      r.fusion_reference = ref.path;
      r.dispatches_saved = ref.medians.dispatches - r.medians.dispatches;
      r.main_saved_ms = ref.medians.main_gpu_ms - r.medians.main_gpu_ms;
      r.fusion_wall_saved_pct = 100 * (1 - r.warm_median_ms / ref.warm_median_ms);
    }
  }
}
console.log(JSON.stringify(reports, (_, v) => typeof v === 'number' ? +v.toFixed(4) : v, 2));
