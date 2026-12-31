// node tools/magi2-projection-clip.mjs GRAPH MODEL OUTPUT.mov [token|accurate|fast]
import assert from 'node:assert/strict';
import { closeSync, existsSync, openSync, readFileSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { resolve } from 'node:path';
import { homedir } from 'node:os';

const [graph, model, output, tier = 'token'] = process.argv.slice(2);
assert(graph && model && output?.endsWith('.mov') && ['token', 'fast', 'accurate'].includes(tier),
  'Expected GRAPH MODEL OUTPUT.mov [token|accurate|fast]');
const bench = process.env.MAGI2_BENCH ?? resolve(homedir(), 'dump/vpipe-build/apps/vpipe/magi2-bench');
const movie = resolve(output);
const log = movie + '.log', stats = movie + '.json';
for (const file of [movie, log, stats]) assert(!existsSync(file), `Already exists: ${file}`);
const { stages } = JSON.parse(readFileSync(graph, 'utf8'));
const cfg = id => stages.find(s => s.id === id)?.config;
const g = cfg('generate-video');
assert(g?.sage_attn && g.sage_pv8 && g.sol_attn && g.sol_tau === 1.5, 'Expected Sol 1.5 + PV8');
assert(cfg('save-video')?.fps === 25 && !stages.some(s => s.type.includes('audio')), 'Expected a silent 25 fps graph');
assert.equal(spawnSync('pgrep', ['-ix', 'vpipe|vpipe_test|magi2-bench|Blender|Valtz|ollama|oMLX|ComfyUI']).status, 1,
  'Another GPU task may be running');
assert.equal(execFileSync('sysctl', ['-n', 'kern.memorystatus_vm_pressure_level'], {encoding:'utf8'}).trim(), '1',
  'Wait for memory pressure to clear before starting');
const env = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('VPIPE_')));
env.VPIPE_MAGI2_WIDE_I8_GEMM = tier;
env.VPIPE_MAGI2_STEP_STATS = '1';
const fd = openSync(log, 'wx');
console.log('Starting', tier, movie, new Date().toISOString());
const start = performance.now();
const result = spawnSync('/usr/bin/caffeinate', ['-i', bench, 'clip', resolve(graph), resolve(model), movie],
  {env, stdio:['ignore', fd, fd]});
const wallSeconds = (performance.now() - start) / 1000;
closeSync(fd);
assert.equal(result.status, 0, `Render failed: ${result.error ?? result.signal ?? result.status}; see ${log}`);
const text = readFileSync(log, 'utf8');
const fusion = tier === 'accurate' ? 'wide8' : 'fused';
assert(text.includes('482B W4A8 DiT, 40 layers') &&
       text.includes(`482B projection tier=${tier}, fusion=${fusion}, expert=kp, sol=both`), 'Unexpected DiT path');
const steps = [...text.matchAll(/\[magi2\] step (\d+)\/16 /g)].map(m => +m[1]);
assert.deepEqual(steps, Array.from({length:16}, (_, i) => i+1));
assert(!/\b(?:nan|inf)\b/i.test(text), 'Non-finite values in render log');
const {streams} = JSON.parse(execFileSync('ffprobe', ['-v','error','-count_frames','-show_entries',
  'stream=codec_type,width,height,avg_frame_rate,nb_read_frames,duration','-of','json',movie]));
const [v] = streams;
assert(streams.length === 1 && v.codec_type === 'video' && v.width === 896 && v.height === 512 &&
       v.avg_frame_rate === '25/1' && +v.nb_read_frames === 250 && +v.duration === 10, 'Unexpected movie format');
const samples = key => {
  const values = [...text.matchAll(new RegExp(`\\b${key}=([\\d.]+)`, 'g'))].map(m => +m[1]);
  assert(values.length && values.every(Number.isFinite), `Missing ${key} telemetry`);
  return values;
};
const info = {tier, fusion, wallSeconds, targetMet:wallSeconds <= 900, steps:steps.length, video:v,
  peakGiB: Math.max(...samples('peak')), minAvailableGiB: Math.min(...samples('available')),
  maxPressure: Math.max(...samples('pressure')), maxSwapGiB: Math.max(...samples('swap'))};
writeFileSync(stats, JSON.stringify(info, null, 2) + '\n', {flag:'wx'});
console.log(info);
