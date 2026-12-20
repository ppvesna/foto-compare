// Port of the preserved Android/OpenCV zone algorithm. See
// docs/algorithms/LEGACY_ZONE_ALGORITHM.md. Do not tune legacy constants here.
(function (root) {
  'use strict';
  const L_BOUNDS = [0, 9, 18, 27, 36, 45, 54, 63, 72, 81, 90, 101];
  const L_CENTERS = [4, 13, 22, 31, 40, 49, 58, 67, 76, 85, 95];
  const C_BOUNDS = [0, 3, 11, 21, 36, 51, 71, Infinity];
  const C_CENTERS = [1, 6.5, 15.5, 28, 43, 60.5, 80];
  const clamp = (x, lo, hi) => Math.max(lo, Math.min(hi, x));
  function bucket(value, bounds) {
    for (let i = 1; i < bounds.length; i++) if (value < bounds[i]) return i - 1;
    return bounds.length - 2;
  }
  function center(id) {
    if (id < 11) return [L_CENTERS[id], 1, 0];
    const i = id - 11;
    return [L_CENTERS[Math.floor(i / 72)], C_CENTERS[Math.floor((i % 72) / 12) + 1],
      (15 + (i % 12) * 30) * Math.PI / 180];
  }
  function distance(first, second, lightWeight = 0.5) {
    const dl = first[0] - second[0];
    const da = first[1] * Math.cos(first[2]) - second[1] * Math.cos(second[2]);
    const db = first[1] * Math.sin(first[2]) - second[1] * Math.sin(second[2]);
    return Math.sqrt(lightWeight * dl * dl + da * da + db * db);
  }
  function descriptor(lab, width, x0, y0, cellWidth, cellHeight) {
    const counts = new Int32Array(803);
    const sumL = new Float64Array(803), sumC = new Float64Array(803);
    const sumSin = new Float64Array(803), sumCos = new Float64Array(803);
    for (let y = y0; y < y0 + cellHeight; y++) {
      for (let x = x0; x < x0 + cellWidth; x++) {
        const p = (y * width + x) * 3;
        const l = lab[p] * 100 / 255, a = lab[p + 1] - 128, b = lab[p + 2] - 128;
        const c = Math.hypot(a, b), cc = bucket(c, C_BOUNDS);
        let h = cc > 0 ? Math.atan2(b, a) : 0;
        if (h < 0) h += 2 * Math.PI;
        const lc = bucket(l, L_BOUNDS);
        const hc = cc === 0 ? 0 : clamp(Math.floor(h * 180 / Math.PI / 30), 0, 11);
        const id = cc === 0 ? lc : 11 + lc * 72 + (cc - 1) * 12 + hc;
        counts[id]++; sumL[id] += l; sumC[id] += c;
        if (cc > 0) { sumSin[id] += Math.sin(h); sumCos[id] += Math.cos(h); }
      }
    }
    // Stable ties retain the lower segment ID, as Kotlin's stable ranking does.
    let first = -1, second = -1;
    for (let id = 0; id < 803; id++) {
      if (!counts[id]) continue;
      if (first < 0 || counts[id] > counts[first]) { second = first; first = id; }
      else if (second < 0 || counts[id] > counts[second]) second = id;
    }
    function color(id) {
      let h = id >= 11 ? Math.atan2(sumSin[id], sumCos[id]) : 0;
      if (h < 0) h += 2 * Math.PI;
      return [sumL[id] / counts[id], sumC[id] / counts[id], h];
    }
    const hasSecond = second >= 0 && counts[second] / (cellWidth * cellHeight) > 0.20 &&
      distance(center(first), center(second), 1) > 15;
    return { first: color(first), second: hasSecond ? color(second) : null };
  }
  function zoneDistance(ref, sample) {
    const main = distance(ref.first, sample.first);
    if (ref.second && sample.second) return (main + distance(ref.second, sample.second)) / 2;
    if (ref.second) return main * 0.7 + distance(ref.second, sample.first) * 0.3;
    if (sample.second) return main * 0.7 + distance(ref.first, sample.second) * 0.3;
    return main;
  }
  function aggregate(values, sourceGrid, mask = false) {
    const grid = sourceGrid / 3;
    const result = mask ? new Uint8Array(grid * grid) : new Float64Array(grid * grid);
    for (let y = 0; y < grid; y++) for (let x = 0; x < grid; x++) {
      let sum = 0, all = true;
      for (let dy = 0; dy < 3; dy++) for (let dx = 0; dx < 3; dx++) {
        const v = values[(y * 3 + dy) * sourceGrid + x * 3 + dx];
        sum += v * v; all = all && !!v;
      }
      result[y * grid + x] = mask ? Number(all) : Math.sqrt(sum / 9);
    }
    return result;
  }
  function score(values, mask) {
    let sum = 0, count = 0;
    for (let i = 0; i < values.length; i++) if (!mask[i]) {
      sum += clamp(100 - 2 * values[i], 0, 100); count++;
    }
    return count ? sum / count : 100;
  }
  // Inputs are OpenCV-compatible 8-bit Lab and gray planes, on a canonical
  // canvas whose dimensions are divisible by 27. Conversion stays in Worker.
  function compare(refLab, sampleLab, refGray, sampleGray, width, height, onProgress) {
    if (width < 27 || height < 27 || width % 27 || height % 27 ||
        refLab.length !== width * height * 3 || sampleLab.length !== refLab.length ||
        refGray.length !== width * height || sampleGray.length !== refGray.length) {
      throw new Error('Invalid Trimatrix canonical image');
    }
    const cw = width / 27, ch = height / 27;
    const level3 = new Float64Array(729), mask3 = new Uint8Array(729);
    for (let row = 0; row < 27; row++) {
      for (let col = 0; col < 27; col++) {
        const index = row * 27 + col, x0 = col * cw, y0 = row * ch;
        level3[index] = zoneDistance(descriptor(refLab, width, x0, y0, cw, ch),
          descriptor(sampleLab, width, x0, y0, cw, ch));
        let emptyRef = 0, emptySample = 0;
        for (let y = y0; y < y0 + ch; y++) for (let x = x0; x < x0 + cw; x++) {
          const i = y * width + x, r = refGray[i], c = sampleGray[i];
          if (r < 20 || r > 235) emptyRef++;
          if (c < 20 || c > 235) emptySample++;
        }
        mask3[index] = Number(emptyRef > cw * ch / 2 || emptySample > cw * ch / 2);
      }
      if (onProgress) onProgress(row + 1);
    }
    const level2 = aggregate(level3, 27), level1 = aggregate(level2, 9), level0 = aggregate(level1, 3);
    const mask2 = aggregate(mask3, 27, true), mask1 = aggregate(mask2, 9, true), mask0 = aggregate(mask1, 3, true);
    const overall = (score(level0, mask0) * 0.5 + score(level1, mask1) * 1.5 +
      score(level2, mask2) * 2 + score(level3, mask3)) / 5;
    let dl = 0, da = 0, db = 0;
    for (let p = 0; p < refLab.length; p += 3) {
      dl += refLab[p] - sampleLab[p]; da += refLab[p + 1] - sampleLab[p + 1];
      db += refLab[p + 2] - sampleLab[p + 2];
    }
    return { score: clamp(overall, 0, 100), level0, level1, level2, level3,
      activeZones: 729 - mask3.reduce((a, b) => a + b, 0),
      shiftDL: dl / (width * height) * 100 / 255,
      shiftDA: da / (width * height), shiftDB: db / (width * height) };
  }
  root.TrimatrixAlgorithm = { compare, descriptor, zoneDistance, aggregate, score, distance };
})(globalThis);
