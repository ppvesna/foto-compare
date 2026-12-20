// Run after web/trimatrix_algorithm.js in a JS runtime or browser.
(function () {
  const api = globalThis.TrimatrixAlgorithm;
  const passed = [];
  function test(name, fn) { fn(); passed.push(name); }
  function assert(value, message) { if (!value) throw new Error(message); }
  function near(a, b) { assert(Math.abs(a - b) < 1e-8, `${a} != ${b}`); }
  function planes(width = 81, height = 81, light = 128, gray = 128) {
    const lab = new Uint8Array(width * height * 3);
    for (let p = 0; p < lab.length; p += 3) { lab[p] = light; lab[p + 1] = 128; lab[p + 2] = 128; }
    return { lab, gray: new Uint8Array(width * height).fill(gray), width, height };
  }
  function compare(a, b) { return api.compare(a.lab, b.lab, a.gray, b.gray, a.width, a.height); }
  test('identical images preserve every level and perfect score', () => {
    const p = planes(), result = compare(p, p);
    near(result.score, 100); assert(result.activeZones === 729, 'active count');
    [1, 9, 81, 729].forEach((size, level) => {
      assert(result[`level${level}`].length === size, 'grid size');
      assert(result[`level${level}`].every(v => v === 0), 'identical delta');
    });
  });
  test('legacy light weight, scale, global shift and level weights', () => {
    const a = planes(), b = planes(81, 81, 153), result = compare(a, b);
    const delta = Math.sqrt(0.5) * 25 * 100 / 255;
    near(result.score, 100 - 2 * delta);
    [0, 1, 2, 3].forEach(level => result[`level${level}`].forEach(v => near(v, delta)));
    near(result.shiftDL, -25 * 100 / 255); near(result.shiftDA, 0); near(result.shiftDB, 0);
  });
  test('RMS propagates a single defect through 729 -> 81 -> 9 -> 1', () => {
    const values = new Float64Array(729); values[0] = 9;
    const l2 = api.aggregate(values, 27), l1 = api.aggregate(l2, 9), l0 = api.aggregate(l1, 3);
    near(l2[0], 3); near(l1[0], 1); near(l0[0], 1 / 3);
    assert(l2.slice(1).every(v => v === 0), 'unaffected zones');
  });
  test('second color is strictly above 20 percent', () => {
    const p = planes(10, 1);
    [0, 1].forEach(i => { p.lab[i * 3 + 1] = 200; });
    assert(api.descriptor(p.lab, 10, 0, 0, 10, 1).second === null, '20% must be ignored');
    p.lab[2 * 3 + 1] = 200;
    assert(api.descriptor(p.lab, 10, 0, 0, 10, 1).second !== null, '30% must be included');
  });
  test('missing secondary color uses the preserved 70/30 blend', () => {
    const a = { first: [50, 0, 0], second: [80, 0, 0] };
    const b = { first: [55, 0, 0], second: null };
    near(api.zoneDistance(a, b), Math.sqrt(0.5) * (5 * 0.7 + 25 * 0.3));
    near(api.zoneDistance(b, a), api.zoneDistance(a, b));
    b.second = [90, 0, 0];
    near(api.zoneDistance(a, b), Math.sqrt(0.5) * (5 + 10) / 2);
  });
  test('legacy empty-zone behavior is retained even for real black/white content', () => {
    const a = planes(81, 81, 20, 0), b = planes(81, 81, 200, 255), result = compare(a, b);
    assert(result.activeZones === 0, 'all zones excluded'); near(result.score, 100);
    assert(result.level3[0] > 0, 'excluded differences still exist');
  });
  test('majority mask excludes a zone when either image is empty', () => {
    const a = planes(), b = planes();
    const positions = [0, 1, 2, 81, 82];
    positions.slice(0, 4).forEach(i => { b.gray[i] = 255; });
    assert(compare(a, b).activeZones === 729, 'less than majority');
    b.gray[positions[4]] = 255;
    assert(compare(a, b).activeZones === 728, 'strict majority');
    assert(compare(b, a).activeZones === 728, 'either image mask');
  });
  test('spatial rearrangement inside a zone preserves its color descriptor', () => {
    const a = planes(), b = planes();
    [0, 1, 2].forEach(i => { a.lab[i * 3 + 1] = 200; });
    [162, 163, 164].forEach(i => { b.lab[i * 3 + 1] = 200; });
    const result = compare(a, b);
    near(result.score, 100); near(result.level3[0], 0);
  });
  test('nonuniform zones combine with the original 10/30/40/20 weighting', () => {
    const a = planes(), b = planes();
    for (let y = 0; y < 3; y++) for (let x = 0; x < 3; x++) b.lab[(y * 81 + x) * 3] = 153;
    const d = Math.sqrt(0.5) * 25 * 100 / 255;
    const expected = 100 - 2 * d * (0.5 / 27 + 1.5 / 81 + 2 / 243 + 1 / 729) / 5;
    near(compare(a, b).score, expected);
  });
  test('invalid canonical dimensions do not silently select the pixel algorithm', () => {
    let failed = false;
    try { compare(planes(28, 27), planes(28, 27)); } catch (_) { failed = true; }
    assert(failed, 'invalid image must fail');
  });
  globalThis.TrimatrixTests = passed;
})();
