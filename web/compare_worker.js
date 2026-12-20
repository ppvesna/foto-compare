const MINOR_DE = 3.0;
const STRONG_DE = 6.0;
const CRITICAL_DE = 12.0;
const TILE_SIZE = 512;
const DEFECT_ZONE_SIZE = 64;

self.onmessage = async (event) => {
  const task = event.data;
  try {
    if (task.type === 'crop') {
      await cropImage(task);
      return;
    }
    if (task.type === 'align') {
      await alignImages(task);
      return;
    }
    if (task.type === 'point') {
      await measurePointPair(task);
      return;
    }
    if (task.type === 'compare') {
      if (task.trimatrixEnabled) await compareTrimatrixImages(task);
      else await compareImages(task);
    }
  } catch (error) {
    self.postMessage({
      type: 'error',
      message: error instanceof Error ? error.message : String(error),
    });
  }
};

function progress(message) {
  self.postMessage({ type: 'progress', message });
}

async function decodeBitmap(value) {
  const bytes = value instanceof Uint8Array ? value : new Uint8Array(value);
  return createImageBitmap(new Blob([bytes]));
}

async function cropImage(task) {
  progress('Применяю границу обработки...');
  const bitmap = await decodeBitmap(task.image);
  const x = clamp(Math.round(task.x), 0, bitmap.width - 1);
  const y = clamp(Math.round(task.y), 0, bitmap.height - 1);
  const width = clamp(Math.round(task.width), 1, bitmap.width - x);
  const height = clamp(Math.round(task.height), 1, bitmap.height - y);
  const canvas = new OffscreenCanvas(width, height);
  const context = canvas.getContext('2d', { alpha: true });
  context.drawImage(bitmap, x, y, width, height, 0, 0, width, height);
  bitmap.close();
  const buffer = await canvasToPng(canvas);
  self.postMessage(
    { type: 'cropResult', bytes: buffer, width, height },
    [buffer],
  );
}

async function measurePointPair(task) {
  progress('Измеряю выбранную точку...');
  const normalizedX = clamp(Number(task.normalizedX) || 0, 0, 1);
  const normalizedY = clamp(Number(task.normalizedY) || 0, 0, 1);
  const diameterMm = Math.max(0.1, Number(task.diameterMm) || 2);
  const pixelsPerMm = Math.max(0.1, Number(task.pixelsPerMm) || 27);

  // Decode and release the images one after another. Apart from keeping the
  // work off Flutter's UI thread, this avoids holding two full-size RGBA
  // buffers in memory for a single point measurement.
  const referenceValue = task.reference;
  task.reference = null;
  const reference = await measurePointImage(
    referenceValue,
    normalizedX,
    normalizedY,
    diameterMm,
    pixelsPerMm,
  );
  const sampleValue = task.sample;
  task.sample = null;
  const sample = await measurePointImage(
    sampleValue,
    normalizedX,
    normalizedY,
    diameterMm,
    pixelsPerMm,
  );

  self.postMessage({
    type: 'pointResult',
    refWidth: reference.width,
    refHeight: reference.height,
    refRed: reference.red,
    refGreen: reference.green,
    refBlue: reference.blue,
    refL: reference.l,
    refA: reference.a,
    refB: reference.b,
    refSampledPixels: reference.sampledPixels,
    sampleWidth: sample.width,
    sampleHeight: sample.height,
    sampleRed: sample.red,
    sampleGreen: sample.green,
    sampleBlue: sample.blue,
    sampleL: sample.l,
    sampleA: sample.a,
    sampleB: sample.b,
    sampleSampledPixels: sample.sampledPixels,
  });
}

async function measurePointImage(
  value,
  normalizedX,
  normalizedY,
  diameterMm,
  pixelsPerMm,
) {
  const bitmap = await decodeBitmap(value);
  const width = bitmap.width;
  const height = bitmap.height;
  const canvas = new OffscreenCanvas(width, height);
  const context = canvas.getContext('2d', { alpha: true });
  context.drawImage(bitmap, 0, 0);
  bitmap.close();
  let imageData = context.getImageData(0, 0, width, height);
  canvas.width = 1;
  canvas.height = 1;

  const x = clamp(Math.round(normalizedX * (width - 1)), 0, width - 1);
  const y = clamp(Math.round(normalizedY * (height - 1)), 0, height - 1);
  const radius = Math.max(0.5, (diameterMm * pixelsPerMm) / 2);
  const radiusSquared = radius * radius;
  const minX = Math.max(0, Math.floor(x - radius));
  const maxX = Math.min(width - 1, Math.ceil(x + radius));
  const minY = Math.max(0, Math.floor(y - radius));
  const maxY = Math.min(height - 1, Math.ceil(y + radius));
  let red = 0;
  let green = 0;
  let blue = 0;
  let l = 0;
  let a = 0;
  let b = 0;
  let count = 0;

  for (let py = minY; py <= maxY; py++) {
    const dy = py - y;
    for (let px = minX; px <= maxX; px++) {
      const dx = px - x;
      if (dx * dx + dy * dy > radiusSquared) continue;
      const index = (py * width + px) * 4;
      if (imageData.data[index + 3] < 250) continue;
      const pixelRed = imageData.data[index];
      const pixelGreen = imageData.data[index + 1];
      const pixelBlue = imageData.data[index + 2];
      const lab = rgbToLab(pixelRed, pixelGreen, pixelBlue);
      red += pixelRed;
      green += pixelGreen;
      blue += pixelBlue;
      l += lab.l;
      a += lab.a;
      b += lab.b;
      count++;
    }
  }

  if (count === 0) {
    const index = (y * width + x) * 4;
    red = imageData.data[index];
    green = imageData.data[index + 1];
    blue = imageData.data[index + 2];
    const lab = rgbToLab(red, green, blue);
    l = lab.l;
    a = lab.a;
    b = lab.b;
    count = 1;
  }
  imageData = null;
  return {
    width,
    height,
    red: red / count,
    green: green / count,
    blue: blue / count,
    l: l / count,
    a: a / count,
    b: b / count,
    sampledPixels: count,
  };
}

async function alignImages(task) {
  progress('Декодирую изображения для совмещения...');
  // Keep the two full-size decodes out of memory at the same time. Large
  // production photos otherwise create an avoidable browser memory peak.
  const referenceBitmap = await decodeBitmap(task.reference);
  task.reference = null;
  const referenceWidth = referenceBitmap.width;
  const referenceHeight = referenceBitmap.height;
  const longPx = Math.max(27, Math.round(task.canonicalLongPx || 1404));
  const maxSourceDim = Math.max(256, Math.round(task.maxSourceDim || 1600));
  let canonicalWidth;
  let canonicalHeight;
  if (referenceWidth >= referenceHeight) {
    canonicalWidth = longPx;
    canonicalHeight = Math.max(
      27,
      Math.round(((referenceHeight / referenceWidth) * longPx) / 27) * 27,
    );
  } else {
    canonicalHeight = longPx;
    canonicalWidth = Math.max(
      27,
      Math.round(((referenceWidth / referenceHeight) * longPx) / 27) * 27,
    );
  }

  const referenceCanvas = new OffscreenCanvas(canonicalWidth, canonicalHeight);
  const referenceContext = referenceCanvas.getContext('2d', { alpha: true });
  referenceContext.drawImage(
    referenceBitmap,
    0,
    0,
    canonicalWidth,
    canonicalHeight,
  );
  referenceBitmap.close();
  const referencePng = await canvasToPng(referenceCanvas);
  referenceCanvas.width = 1;
  referenceCanvas.height = 1;

  const sampleBitmap = await decodeBitmap(task.sample);
  task.sample = null;
  const sampleWidth = sampleBitmap.width;
  const sampleHeight = sampleBitmap.height;
  const sourceScale = maxSourceDim / Math.max(sampleWidth, sampleHeight);
  const sourceWidth = Math.max(1, Math.round(sampleWidth * sourceScale));
  const sourceHeight = Math.max(1, Math.round(sampleHeight * sourceScale));
  const sourceCanvas = new OffscreenCanvas(sourceWidth, sourceHeight);
  const sourceContext = sourceCanvas.getContext('2d', { alpha: true });
  sourceContext.drawImage(sampleBitmap, 0, 0, sourceWidth, sourceHeight);
  sampleBitmap.close();
  let sourceData = sourceContext.getImageData(0, 0, sourceWidth, sourceHeight);
  sourceCanvas.width = 1;
  sourceCanvas.height = 1;

  const referencePoints = scaledPointPairs(
    task.referencePoints,
    canonicalWidth / referenceWidth,
    canonicalHeight / referenceHeight,
  );
  const samplePoints = scaledPointPairs(
    task.samplePoints,
    sourceScale,
    sourceScale,
  );
  const alignment = chooseAlignmentHomography(
    samplePoints,
    referencePoints,
    sourceWidth,
    sourceHeight,
    canonicalWidth,
    canonicalHeight,
  );
  if (!alignment) throw new Error('Не удалось рассчитать преобразование точек');

  progress('Совмещаю образец в фоновом потоке...');
  const warped = warpPerspective(
    sourceData,
    alignment.h,
    canonicalWidth,
    canonicalHeight,
  );
  sourceData = null;
  const reprojError = reprojectionError(
    alignment.h,
    samplePoints,
    referencePoints,
  );
  const fourPointPerspective = alignment.projective && samplePoints.length <= 4;
  const quality = fourPointPerspective
    ? (reprojError < 18 ? 'warning' : 'fail')
    : reprojError < 3
      ? 'excellent'
      : reprojError < 6
        ? 'good'
        : reprojError < 18
          ? 'warning'
          : 'fail';
  const confidence = fourPointPerspective
    ? 0.5
    : reprojError < 6
      ? 0.75
      : reprojError < 18
        ? 0.5
        : 0.25;

  progress('Кодирую результат совмещения...');
  const alignedPng = await imageDataToPng(warped);
  const homography = new Float64Array(alignment.h).buffer;
  self.postMessage(
    {
      type: 'alignResult',
      alignedPng,
      referencePng,
      homography,
      reprojError,
      confidence,
      quality,
    },
    [alignedPng, referencePng, homography],
  );
}

function scaledPointPairs(value, scaleX, scaleY) {
  const raw = value instanceof Float64Array ? value : new Float64Array(value);
  const points = [];
  for (let index = 0; index + 1 < raw.length; index += 2) {
    points.push({ x: raw[index] * scaleX, y: raw[index + 1] * scaleY });
  }
  return points;
}

function chooseAlignmentHomography(
  sourcePoints,
  targetPoints,
  sourceWidth,
  sourceHeight,
  targetWidth,
  targetHeight,
) {
  const similarity = similarityHomography(sourcePoints, targetPoints);
  if (!similarity) return null;
  let best = similarity;
  let bestError = reprojectionError(best, sourcePoints, targetPoints);
  let projective = false;
  if (bestError <= 3) return { h: best, projective };

  const affine = affineHomography(sourcePoints, targetPoints);
  if (affine) {
    const affineError = reprojectionError(affine, sourcePoints, targetPoints);
    if (affineError <= 3 || affineError < bestError * 0.70) {
      best = affine;
      bestError = affineError;
    }
  }

  const perspective = projectiveHomography(sourcePoints, targetPoints);
  if (
    perspective &&
    usableHomography(
      perspective,
      sourceWidth,
      sourceHeight,
      targetWidth,
      targetHeight,
    )
  ) {
    const perspectiveError = reprojectionError(
      perspective,
      sourcePoints,
      targetPoints,
    );
    const needsPerspective = bestError > 3 || perspectiveError > 0.5;
    if (needsPerspective && perspectiveError < bestError * 0.55) {
      return { h: perspective, projective: true };
    }
  }
  return { h: best, projective };
}

function similarityHomography(source, target) {
  if (source.length < 2 || source.length !== target.length) return null;
  const rows = source.length * 2;
  const matrix = Array.from({ length: rows }, () => Array(4).fill(0));
  const values = Array(rows).fill(0);
  for (let index = 0; index < source.length; index++) {
    const { x, y } = source[index];
    const { x: u, y: v } = target[index];
    matrix[index * 2] = [x, -y, 1, 0];
    values[index * 2] = u;
    matrix[index * 2 + 1] = [y, x, 0, 1];
    values[index * 2 + 1] = v;
  }
  const result = solveLeastSquares(matrix, values, 4);
  return result
    ? [result[0], -result[1], result[2], result[1], result[0], result[3], 0, 0, 1]
    : null;
}

function affineHomography(source, target) {
  if (source.length < 3 || source.length !== target.length) return null;
  const rows = source.length * 2;
  const matrix = Array.from({ length: rows }, () => Array(6).fill(0));
  const values = Array(rows).fill(0);
  for (let index = 0; index < source.length; index++) {
    const { x, y } = source[index];
    const { x: u, y: v } = target[index];
    matrix[index * 2] = [x, y, 1, 0, 0, 0];
    values[index * 2] = u;
    matrix[index * 2 + 1] = [0, 0, 0, x, y, 1];
    values[index * 2 + 1] = v;
  }
  const result = solveLeastSquares(matrix, values, 6);
  return result
    ? [result[0], result[1], result[2], result[3], result[4], result[5], 0, 0, 1]
    : null;
}

function projectiveHomography(source, target) {
  if (source.length < 4 || source.length !== target.length) return null;
  const rows = source.length * 2;
  const matrix = Array.from({ length: rows }, () => Array(8).fill(0));
  const values = Array(rows).fill(0);
  for (let index = 0; index < source.length; index++) {
    const { x, y } = source[index];
    const { x: u, y: v } = target[index];
    matrix[index * 2] = [x, y, 1, 0, 0, 0, -u * x, -u * y];
    values[index * 2] = u;
    matrix[index * 2 + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y];
    values[index * 2 + 1] = v;
  }
  const result = solveLeastSquares(matrix, values, 8);
  return result
    ? [result[0], result[1], result[2], result[3], result[4], result[5], result[6], result[7], 1]
    : null;
}

function solveLeastSquares(matrix, values, columns) {
  const normal = Array.from({ length: columns }, () => Array(columns).fill(0));
  const rhs = Array(columns).fill(0);
  for (let row = 0; row < matrix.length; row++) {
    for (let left = 0; left < columns; left++) {
      rhs[left] += matrix[row][left] * values[row];
      for (let right = 0; right < columns; right++) {
        normal[left][right] += matrix[row][left] * matrix[row][right];
      }
    }
  }
  return solveLinear(normal, rhs);
}

function solveLinear(matrix, values) {
  const size = values.length;
  const work = matrix.map((row, index) => [...row, values[index]]);
  for (let column = 0; column < size; column++) {
    let pivot = column;
    let pivotValue = Math.abs(work[column][column]);
    for (let row = column + 1; row < size; row++) {
      const value = Math.abs(work[row][column]);
      if (value > pivotValue) {
        pivot = row;
        pivotValue = value;
      }
    }
    if (pivotValue < 1e-10) return null;
    [work[column], work[pivot]] = [work[pivot], work[column]];
    for (let row = column + 1; row < size; row++) {
      const factor = work[row][column] / work[column][column];
      for (let index = column; index <= size; index++) {
        work[row][index] -= factor * work[column][index];
      }
    }
  }
  const result = Array(size).fill(0);
  for (let row = size - 1; row >= 0; row--) {
    result[row] = work[row][size];
    for (let column = row + 1; column < size; column++) {
      result[row] -= work[row][column] * result[column];
    }
    result[row] /= work[row][row];
  }
  return result;
}

function reprojectionError(homography, source, target) {
  let total = 0;
  for (let index = 0; index < source.length; index++) {
    const point = source[index];
    const divisor = homography[6] * point.x + homography[7] * point.y + homography[8];
    const x = (homography[0] * point.x + homography[1] * point.y + homography[2]) / divisor;
    const y = (homography[3] * point.x + homography[4] * point.y + homography[5]) / divisor;
    total += Math.hypot(x - target[index].x, y - target[index].y);
  }
  return total / source.length;
}

function usableHomography(homography, sourceWidth, sourceHeight, targetWidth, targetHeight) {
  const corners = [
    { x: 0, y: 0 },
    { x: sourceWidth, y: 0 },
    { x: sourceWidth, y: sourceHeight },
    { x: 0, y: sourceHeight },
  ];
  const mapped = [];
  for (const point of corners) {
    const divisor = homography[6] * point.x + homography[7] * point.y + homography[8];
    if (Math.abs(divisor) < 1e-9) return false;
    const x = (homography[0] * point.x + homography[1] * point.y + homography[2]) / divisor;
    const y = (homography[3] * point.x + homography[4] * point.y + homography[5]) / divisor;
    if (!Number.isFinite(x) || !Number.isFinite(y)) return false;
    mapped.push({ x, y });
  }
  const xs = mapped.map((point) => point.x);
  const ys = mapped.map((point) => point.y);
  const area = (Math.max(...xs) - Math.min(...xs)) * (Math.max(...ys) - Math.min(...ys));
  const targetArea = Math.max(1, targetWidth * targetHeight);
  return area > targetArea * 0.05 && area < targetArea * 20;
}

function invertHomography(homography) {
  const [a, b, c, d, e, f, g, h, i] = homography;
  const A = e * i - f * h;
  const B = -(d * i - f * g);
  const C = d * h - e * g;
  const D = -(b * i - c * h);
  const E = a * i - c * g;
  const F = -(a * h - b * g);
  const G = b * f - c * e;
  const H = -(a * f - c * d);
  const I = a * e - b * d;
  const determinant = a * A + b * B + c * C;
  if (Math.abs(determinant) < 1e-12) return Array(9).fill(0);
  return [A, D, G, B, E, H, C, F, I].map((value) => value / determinant);
}

function warpPerspective(source, homography, width, height) {
  const inverse = invertHomography(homography);
  const output = new ImageData(width, height);
  const maxX = source.width - 1;
  const maxY = source.height - 1;
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const wx = inverse[0] * x + inverse[1] * y + inverse[2];
      const wy = inverse[3] * x + inverse[4] * y + inverse[5];
      const wz = inverse[6] * x + inverse[7] * y + inverse[8];
      const sourceX = wx / wz;
      const sourceY = wy / wz;
      if (sourceX < 0 || sourceY < 0 || sourceX > maxX || sourceY > maxY) continue;
      const x0 = Math.floor(sourceX);
      const y0 = Math.floor(sourceY);
      const x1 = Math.min(x0 + 1, maxX);
      const y1 = Math.min(y0 + 1, maxY);
      const fractionX = sourceX - x0;
      const fractionY = sourceY - y0;
      const targetIndex = (y * width + x) * 4;
      const p00 = (y0 * source.width + x0) * 4;
      const p10 = (y0 * source.width + x1) * 4;
      const p01 = (y1 * source.width + x0) * 4;
      const p11 = (y1 * source.width + x1) * 4;
      for (let channel = 0; channel < 3; channel++) {
        output.data[targetIndex + channel] = Math.round(
          bilinear(
            source.data[p00 + channel],
            source.data[p10 + channel],
            source.data[p01 + channel],
            source.data[p11 + channel],
            fractionX,
            fractionY,
          ),
        );
      }
      output.data[targetIndex + 3] = 255;
    }
    if (y % 64 === 0) {
      progress(`Совмещение: ${Math.round((y / Math.max(1, height)) * 100)}%`);
    }
  }
  return output;
}

function bilinear(a, b, c, d, x, y) {
  return a * (1 - x) * (1 - y) + b * x * (1 - y) + c * (1 - x) * y + d * x * y;
}

async function compareImages(task) {
  progress('Декодирую изображения в фоновом потоке...');
  const [refBitmap, cmpBitmap] = await Promise.all([
    decodeBitmap(task.reference),
    decodeBitmap(task.sample),
  ]);
  const width = refBitmap.width;
  const height = refBitmap.height;
  const refCanvas = new OffscreenCanvas(width, height);
  const cmpCanvas = new OffscreenCanvas(width, height);
  const refContext = refCanvas.getContext('2d', { alpha: true });
  const cmpContext = cmpCanvas.getContext('2d', { alpha: true });
  refContext.drawImage(refBitmap, 0, 0);
  cmpContext.drawImage(cmpBitmap, 0, 0, width, height);
  const refData = refContext.getImageData(0, 0, width, height);
  const cmpData = cmpContext.getImageData(0, 0, width, height);
  const sampleWidth = cmpBitmap.width;
  const sampleHeight = cmpBitmap.height;
  refBitmap.close();
  cmpBitmap.close();

  progress('Нормализую яркость...');
  normalizeLuminance(refData.data, cmpData.data);

  progress('Строю контуры и готовлю Lab-расчёт...');
  const formula = task.deltaEFormula || 'cie76';
  const refEdges = buildEdges(refData.data, width, height);
  const cmpEdges = buildEdges(cmpData.data, width, height);
  const shift = estimateResidualShift(
    refEdges.luma,
    cmpEdges.luma,
    refData.data,
    cmpData.data,
    width,
    height,
  );

  const pixelStep = clamp(Math.round(task.pixelStep || 1), 1, 4);
  const edgeRadius = clamp(Math.round(task.edgeTolerance || 0), 0, 6);
  const color = await compareColor({
    refData: refData.data,
    cmpData: cmpData.data,
    refMask: refEdges.mask,
    cmpMask: cmpEdges.mask,
    width,
    height,
    shift,
    pixelStep,
    edgeRadius,
    formula,
  });

  let geometry = null;
  if (task.includeGeometry) {
    progress('Проверяю ЧБ геометрию...');
    geometry = await compareGeometry(
      refEdges.mask,
      cmpEdges.mask,
      width,
      height,
      shift,
    );
  }

  progress('Формирую карты сравнения...');
  // Кодируем карты последовательно. Параллельные convertToBlob
  // удерживали в памяти сразу несколько полноразмерных canvas.
  const diffPng = await imageDataToPng(color.map);
  const geometryPng = geometry ? await imageDataToPng(geometry.map) : null;
  let refCanonical = null;
  let cmpCanonical = null;
  if (task.includeCanonical) {
    refCanonical = await canvasToPng(refCanvas);
    cmpContext.putImageData(cmpData, 0, 0);
    cmpCanonical = await canvasToPng(cmpCanvas);
  }
  const totalPixels = color.validPixels || width * height;
  const meanDeltaE = color.deltaSum / totalPixels;
  const similarity = clamp((1 - clamp(meanDeltaE / CRITICAL_DE, 0, 1)) * 100, 0, 100);

  const result = {
    type: 'compareResult',
    similarity,
    diffPixels: color.diffPixels,
    totalPixels,
    refWidth: width,
    refHeight: height,
    sampleWidth,
    sampleHeight,
    meanDeltaE,
    maxDeltaE: color.maxDeltaE,
    defectZoneCount: color.defectZones.size,
    defectAreaPercent: totalPixels ? (color.diffPixels / totalPixels) * 100 : 0,
    diffPng,
    geometryScore: geometry ? geometry.score : null,
    geometryShiftPx: Math.hypot(shift.x, shift.y),
    geometryMissingPercent: geometry ? geometry.missingPercent : null,
    geometryExtraPercent: geometry ? geometry.extraPercent : null,
    geometryOverlapPixels: geometry ? geometry.overlap : null,
    geometryMissingPixels: geometry ? geometry.missing : null,
    geometryExtraPixels: geometry ? geometry.extra : null,
    geometryPng,
    refCanonical,
    cmpCanonical,
  };
  const transfers = [diffPng];
  if (geometryPng) transfers.push(geometryPng);
  if (refCanonical) transfers.push(refCanonical);
  if (cmpCanonical) transfers.push(cmpCanonical);
  self.postMessage(result, transfers);
}

async function compareColor(options) {
  const {
    refData,
    cmpData,
    refMask,
    cmpMask,
    width,
    height,
    shift,
    pixelStep,
    edgeRadius,
    formula,
  } = options;
  const mapWidth = Math.ceil(width / pixelStep);
  const mapHeight = Math.ceil(height / pixelStep);
  const map = new ImageData(mapWidth, mapHeight);
  const zoneCols = Math.ceil(width / DEFECT_ZONE_SIZE);
  const defectZones = new Set();
  let deltaSum = 0;
  let maxDeltaE = 0;
  let diffPixels = 0;
  let validPixels = 0;
  const totalTiles = Math.ceil(width / TILE_SIZE) * Math.ceil(height / TILE_SIZE);
  let doneTiles = 0;

  for (let y0 = 0; y0 < height; y0 += TILE_SIZE) {
    const y1 = Math.min(height, y0 + TILE_SIZE);
    for (let x0 = 0; x0 < width; x0 += TILE_SIZE) {
      const x1 = Math.min(width, x0 + TILE_SIZE);
      for (let y = y0; y < y1; y += pixelStep) {
        for (let x = x0; x < x1; x += pixelStep) {
          const cx = x + shift.x;
          const cy = y + shift.y;
          if (cx < 0 || cy < 0 || cx >= width || cy >= height) continue;
          const refIndex = y * width + x;
          const cmpIndex = cy * width + cx;
          if (noData(refData, refIndex) || noData(cmpData, cmpIndex)) continue;
          const weight = Math.min(pixelStep, width - x) * Math.min(pixelStep, height - y);
          const delta = edgeAwareDeltaE({
            refData,
            cmpData,
            refMask,
            cmpMask,
            width,
            height,
            refIndex,
            cmpIndex,
            x,
            y,
            cx,
            cy,
            radius: edgeRadius,
            formula,
          });
          deltaSum += delta * weight;
          maxDeltaE = Math.max(maxDeltaE, delta);
          validPixels += weight;
          if (delta >= MINOR_DE) diffPixels += weight;
          if (delta >= STRONG_DE) {
            defectZones.add(Math.floor(y / DEFECT_ZONE_SIZE) * zoneCols + Math.floor(x / DEFECT_ZONE_SIZE));
          }
          setDeltaPixel(map.data, Math.floor(y / pixelStep) * mapWidth + Math.floor(x / pixelStep), delta);
        }
      }
      doneTiles++;
      progress(
        pixelStep === 1
          ? `Точная Delta E: тайл ${doneTiles} / ${totalTiles}`
          : `Delta E уровня 2: тайл ${doneTiles} / ${totalTiles}`,
      );
      await Promise.resolve();
    }
  }
  return { map, deltaSum, maxDeltaE, diffPixels, validPixels, defectZones };
}

async function compareGeometry(refMask, cmpMask, width, height, shift) {
  const map = new ImageData(width, height);
  let refCount = 0;
  let cmpCount = 0;
  let overlap = 0;
  let missing = 0;
  let extra = 0;
  const reportStep = Math.max(64, Math.floor(height / 24));
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      const index = y * width + x;
      const refHas = refMask[index] === 1;
      if (refHas) refCount++;
      const cx = x + shift.x;
      const cy = y + shift.y;
      const cmpHas = cx >= 0 && cy >= 0 && cx < width && cy < height && cmpMask[cy * width + cx] === 1;
      if (cmpHas) cmpCount++;
      if (refHas && cmpHas) {
        overlap++;
      } else if (refHas) {
        missing++;
        setRgba(map.data, index, 40, 90, 255, 210);
      } else if (cmpHas) {
        extra++;
        setRgba(map.data, index, 230, 30, 120, 210);
      }
    }
    if (y % reportStep === 0) {
      progress(`ЧБ геометрия: ${Math.round((y / Math.max(1, height)) * 100)}%`);
      await Promise.resolve();
    }
  }
  const union = refCount + cmpCount - overlap;
  return {
    map,
    score: union === 0 ? 100 : clamp((overlap / union) * 100, 0, 100),
    overlap,
    missing,
    extra,
    missingPercent: refCount === 0 ? 0 : (missing / refCount) * 100,
    extraPercent: cmpCount === 0 ? 0 : (extra / cmpCount) * 100,
  };
}

function normalizeLuminance(ref, cmp) {
  let refSum = 0;
  let cmpSum = 0;
  let refCount = 0;
  let cmpCount = 0;
  for (let i = 0; i < ref.length; i += 4) {
    if (ref[i + 3] >= 250) {
      refSum += lumaRgb(ref[i], ref[i + 1], ref[i + 2]);
      refCount++;
    }
    if (cmp[i + 3] >= 250) {
      cmpSum += lumaRgb(cmp[i], cmp[i + 1], cmp[i + 2]);
      cmpCount++;
    }
  }
  const refMean = refCount ? refSum / refCount : 0;
  const cmpMean = cmpCount ? cmpSum / cmpCount : 0;
  const scale = cmpMean < 1 ? 1 : refMean / cmpMean;
  if (Math.abs(scale - 1) < 0.001) return;
  for (let i = 0; i < cmp.length; i += 4) {
    cmp[i] = clamp(Math.round(cmp[i] * scale), 0, 255);
    cmp[i + 1] = clamp(Math.round(cmp[i + 1] * scale), 0, 255);
    cmp[i + 2] = clamp(Math.round(cmp[i + 2] * scale), 0, 255);
  }
}

function buildEdges(data, width, height) {
  const pixels = width * height;
  // Для поиска сдвига достаточно 8-битной яркости. Float32Array
  // занимал в четыре раза больше памяти без пользы для этого этапа.
  const luma = new Uint8Array(pixels);
  const mask = new Uint8Array(pixels);
  for (let i = 0; i < pixels; i++) {
    const p = i * 4;
    luma[i] = Math.round(lumaRgb(data[p], data[p + 1], data[p + 2]));
  }
  let sum = 0;
  let maxGradient = 0;
  let count = 0;
  for (let y = 1; y < height - 1; y++) {
    for (let x = 1; x < width - 1; x++) {
      const i = y * width + x;
      const gradient = Math.abs(luma[i + 1] - luma[i - 1]) + Math.abs(luma[i + width] - luma[i - width]);
      sum += gradient;
      maxGradient = Math.max(maxGradient, gradient);
      count++;
    }
  }
  const mean = count ? sum / count : 0;
  const threshold = Math.max(18, mean * 2.4, maxGradient * 0.16);
  for (let y = 1; y < height - 1; y++) {
    for (let x = 1; x < width - 1; x++) {
      const i = y * width + x;
      const gradient = Math.abs(luma[i + 1] - luma[i - 1]) + Math.abs(luma[i + width] - luma[i - width]);
      if (!noData(data, i) && gradient >= threshold) mask[i] = 1;
    }
  }
  return { luma, mask };
}

function estimateResidualShift(refLuma, cmpLuma, refData, cmpData, width, height) {
  const maxDim = Math.max(width, height);
  const sampleStep = Math.max(1, Math.round(maxDim / 260));
  const maxAccepted = Math.max(4, Math.round(maxDim / 450));
  const radius = Math.max(4, Math.min(12, maxAccepted + 2));
  const margin = radius + sampleStep * 2;
  let bestScore = Infinity;
  let bestX = 0;
  let bestY = 0;
  for (let dy = -radius; dy <= radius; dy++) {
    for (let dx = -radius; dx <= radius; dx++) {
      let score = 0;
      let count = 0;
      for (let y = margin; y < height - margin; y += sampleStep) {
        const cy = y + dy;
        for (let x = margin; x < width - margin; x += sampleStep) {
          const cx = x + dx;
          const ri = y * width + x;
          const ci = cy * width + cx;
          if (noData(refData, ri) || noData(cmpData, ci)) continue;
          score += Math.abs(refLuma[ri] - cmpLuma[ci]);
          count++;
        }
      }
      if (count && score / count < bestScore) {
        bestScore = score / count;
        bestX = dx;
        bestY = dy;
      }
    }
  }
  return Math.abs(bestX) <= maxAccepted && Math.abs(bestY) <= maxAccepted
    ? { x: bestX, y: bestY }
    : { x: 0, y: 0 };
}

function edgeAwareDeltaE(options) {
  const raw = labDeltaRgb(options.refData, options.refIndex, options.cmpData, options.cmpIndex, options.formula);
  if (options.radius <= 0 || raw < MINOR_DE) return raw;
  const nearRef = edgeNear(options.refMask, options.width, options.height, options.x, options.y, options.radius);
  const nearCmp = edgeNear(options.cmpMask, options.width, options.height, options.cx, options.cy, options.radius);
  if (!nearRef && !nearCmp) return raw;
  const local = Math.min(
    minLocalDelta(options.refData, options.refIndex, options.cmpData, options.width, options.height, options.cx, options.cy, options.radius, options.formula),
    minLocalDelta(options.cmpData, options.cmpIndex, options.refData, options.width, options.height, options.x, options.y, options.radius, options.formula),
  );
  let corrected = Math.min(raw, local);
  if (nearRef && nearCmp && local < raw) corrected *= 0.42;
  return corrected;
}

function minLocalDelta(sourceData, sourceIndex, targetData, width, height, cx, cy, radius, formula) {
  let best = Infinity;
  for (let y = Math.max(0, cy - radius); y <= Math.min(height - 1, cy + radius); y++) {
    for (let x = Math.max(0, cx - radius); x <= Math.min(width - 1, cx + radius); x++) {
      best = Math.min(best, labDeltaRgb(sourceData, sourceIndex, targetData, y * width + x, formula));
    }
  }
  return best;
}

function edgeNear(mask, width, height, cx, cy, radius) {
  for (let y = Math.max(1, cy - radius); y <= Math.min(height - 2, cy + radius); y++) {
    for (let x = Math.max(1, cx - radius); x <= Math.min(width - 2, cx + radius); x++) {
      if (mask[y * width + x] === 1) return true;
    }
  }
  return false;
}

function labDeltaRgb(first, firstIndex, second, secondIndex, formula) {
  const fp = firstIndex * 4;
  const fr = pivotRgb(first[fp]);
  const fg = pivotRgb(first[fp + 1]);
  const fb = pivotRgb(first[fp + 2]);
  const fx = pivotXyz((fr * 0.4124564 + fg * 0.3575761 + fb * 0.1804375) / 0.95047);
  const fy = pivotXyz(fr * 0.2126729 + fg * 0.7151522 + fb * 0.0721750);
  const fz = pivotXyz((fr * 0.0193339 + fg * 0.1191920 + fb * 0.9503041) / 1.08883);
  const l1 = 116 * fy - 16;
  const a1 = 500 * (fx - fy);
  const b1 = 200 * (fy - fz);

  const sp = secondIndex * 4;
  const sr = pivotRgb(second[sp]);
  const sg = pivotRgb(second[sp + 1]);
  const sb = pivotRgb(second[sp + 2]);
  const sx = pivotXyz((sr * 0.4124564 + sg * 0.3575761 + sb * 0.1804375) / 0.95047);
  const sy = pivotXyz(sr * 0.2126729 + sg * 0.7151522 + sb * 0.0721750);
  const sz = pivotXyz((sr * 0.0193339 + sg * 0.1191920 + sb * 0.9503041) / 1.08883);
  const l2 = 116 * sy - 16;
  const a2 = 500 * (sx - sy);
  const b2 = 200 * (sy - sz);
  if (formula === 'cie94GraphicArts') return deltaE94(l1, a1, b1, l2, a2, b2);
  if (formula === 'ciede2000') return deltaE2000(l1, a1, b1, l2, a2, b2);
  if (formula === 'cmc21') return deltaECmc21(l1, a1, b1, l2, a2, b2);
  return deltaE76(l1, a1, b1, l2, a2, b2);
}

function deltaE76(l1, a1, b1, l2, a2, b2) {
  const dl = l1 - l2;
  const da = a1 - a2;
  const db = b1 - b2;
  return Math.sqrt(dl * dl + da * da + db * db);
}

function deltaE94(l1, a1, b1, l2, a2, b2) {
  const dl = l1 - l2;
  const c1 = Math.hypot(a1, b1);
  const c2 = Math.hypot(a2, b2);
  const dc = c1 - c2;
  const da = a1 - a2;
  const db = b1 - b2;
  const dh2 = Math.max(0, da * da + db * db - dc * dc);
  const sc = 1 + 0.045 * c1;
  const sh = 1 + 0.015 * c1;
  return Math.sqrt(dl * dl + (dc / sc) ** 2 + dh2 / (sh * sh));
}

function deltaE2000(l1, a1, b1, l2, a2, b2) {
  const c1 = Math.hypot(a1, b1);
  const c2 = Math.hypot(a2, b2);
  const cBar = (c1 + c2) / 2;
  const cBar7 = cBar ** 7;
  const g = 0.5 * (1 - Math.sqrt(cBar7 / (cBar7 + 6103515625)));
  const a1p = (1 + g) * a1;
  const a2p = (1 + g) * a2;
  const c1p = Math.hypot(a1p, b1);
  const c2p = Math.hypot(a2p, b2);
  const h1p = hueDegrees(b1, a1p);
  const h2p = hueDegrees(b2, a2p);
  const dlp = l2 - l1;
  const dcp = c2p - c1p;
  let dhp = h2p - h1p;
  if (c1p * c2p === 0) dhp = 0;
  else if (dhp > 180) dhp -= 360;
  else if (dhp < -180) dhp += 360;
  const dhTerm = 2 * Math.sqrt(c1p * c2p) * sinDegrees(dhp / 2);
  const lp = (l1 + l2) / 2;
  const cp = (c1p + c2p) / 2;
  let hp;
  if (c1p * c2p === 0) hp = h1p + h2p;
  else if (Math.abs(h1p - h2p) <= 180) hp = (h1p + h2p) / 2;
  else if (h1p + h2p < 360) hp = (h1p + h2p + 360) / 2;
  else hp = (h1p + h2p - 360) / 2;
  const t = 1
    - 0.17 * cosDegrees(hp - 30)
    + 0.24 * cosDegrees(2 * hp)
    + 0.32 * cosDegrees(3 * hp + 6)
    - 0.20 * cosDegrees(4 * hp - 63);
  const sl = 1 + (0.015 * (lp - 50) ** 2) / Math.sqrt(20 + (lp - 50) ** 2);
  const sc = 1 + 0.045 * cp;
  const sh = 1 + 0.015 * cp * t;
  const deltaTheta = 30 * Math.exp(-Math.pow((hp - 275) / 25, 2));
  const cp7 = cp ** 7;
  const rc = 2 * Math.sqrt(cp7 / (cp7 + 6103515625));
  const rt = -rc * sinDegrees(2 * deltaTheta);
  const lt = dlp / sl;
  const ct = dcp / sc;
  const ht = dhTerm / sh;
  return Math.sqrt(lt * lt + ct * ct + ht * ht + rt * ct * ht);
}

function deltaECmc21(l1, a1, b1, l2, a2, b2) {
  const dl = l1 - l2;
  const c1 = Math.hypot(a1, b1);
  const c2 = Math.hypot(a2, b2);
  const dc = c1 - c2;
  const da = a1 - a2;
  const db = b1 - b2;
  const dh2 = Math.max(0, da * da + db * db - dc * dc);
  const h1 = hueDegrees(b1, a1);
  const f = Math.sqrt(c1 ** 4 / (c1 ** 4 + 1900));
  const t = h1 >= 164 && h1 <= 345
    ? 0.56 + Math.abs(0.2 * cosDegrees(h1 + 168))
    : 0.36 + Math.abs(0.4 * cosDegrees(h1 + 35));
  const sl = l1 < 16 ? 0.511 : (0.040975 * l1) / (1 + 0.01765 * l1);
  const sc = (0.0638 * c1) / (1 + 0.0131 * c1) + 0.638;
  const sh = sc * (f * t + 1 - f);
  return Math.sqrt((dl / (2 * sl)) ** 2 + (dc / sc) ** 2 + dh2 / (sh * sh));
}

function hueDegrees(b, a) {
  const value = (Math.atan2(b, a) * 180) / Math.PI;
  return value < 0 ? value + 360 : value;
}

function sinDegrees(value) {
  return Math.sin((value * Math.PI) / 180);
}

function cosDegrees(value) {
  return Math.cos((value * Math.PI) / 180);
}

function setDeltaPixel(data, index, delta) {
  if (delta < MINOR_DE) return;
  if (delta < STRONG_DE) {
    const alpha = Math.round(((delta - MINOR_DE) / (STRONG_DE - MINOR_DE)) * 210);
    setRgba(data, index, 30, 210, 30, alpha);
  } else if (delta < CRITICAL_DE) {
    const alpha = clamp(Math.round(180 + ((delta - STRONG_DE) / (CRITICAL_DE - STRONG_DE)) * 50), 0, 230);
    setRgba(data, index, 255, 170, 0, alpha);
  } else {
    setRgba(data, index, 240, 20, 20, 230);
  }
}

function setRgba(data, index, r, g, b, a) {
  const p = index * 4;
  data[p] = r;
  data[p + 1] = g;
  data[p + 2] = b;
  data[p + 3] = a;
}

function noData(data, pixelIndex) {
  return data[pixelIndex * 4 + 3] < 250;
}

function lumaRgb(r, g, b) {
  return r * 0.299 + g * 0.587 + b * 0.114;
}

function pivotRgb(value) {
  const c = value / 255;
  return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

function pivotXyz(value) {
  return value > 0.008856 ? Math.pow(value, 1 / 3) : 7.787 * value + 16 / 116;
}

function rgbToLab(red, green, blue) {
  const r = pivotRgb(red);
  const g = pivotRgb(green);
  const b = pivotRgb(blue);
  const fx = pivotXyz(
    (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047,
  );
  const fy = pivotXyz(r * 0.2126729 + g * 0.7151522 + b * 0.0721750);
  const fz = pivotXyz(
    (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883,
  );
  return {
    l: 116 * fy - 16,
    a: 500 * (fx - fy),
    b: 200 * (fy - fz),
  };
}

async function imageDataToPng(imageData) {
  const canvas = new OffscreenCanvas(imageData.width, imageData.height);
  canvas.getContext('2d', { alpha: true }).putImageData(imageData, 0, 0);
  return canvasToPng(canvas);
}

async function canvasToPng(canvas) {
  const blob = await canvas.convertToBlob({ type: 'image/png' });
  return blob.arrayBuffer();
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(max, value));
}

// Legacy Trimatrix path is separate from pixel comparison: no luminance
// normalization, residual-shift correction or edge tolerance changes its zones.
async function compareTrimatrixImages(task) {
  importScripts('trimatrix_algorithm.js?v=20261206-1');
  const width = Math.ceil((task.widthMm || 100) * 14 / 27) * 27;
  const height = Math.ceil((task.heightMm || 100) * 14 / 27) * 27;
  async function canonical(bytes) {
    const bitmap = await decodeBitmap(bytes);
    const canvas = new OffscreenCanvas(width, height);
    const ctx = canvas.getContext('2d', { alpha: false });
    ctx.fillStyle = '#000'; ctx.fillRect(0, 0, width, height);
    const scale = Math.min(width / bitmap.width, height / bitmap.height);
    const w = Math.round(bitmap.width * scale), h = Math.round(bitmap.height * scale);
    ctx.drawImage(bitmap, Math.floor((width - w) / 2), Math.floor((height - h) / 2), w, h);
    bitmap.close();
    const image = ctx.getImageData(0, 0, width, height);
    const lab = new Uint8Array(width * height * 3), gray = new Uint8Array(width * height);
    for (let i = 0; i < gray.length; i++) {
      const p = i * 4, rgb = image.data;
      const value = rgbToLab(rgb[p], rgb[p + 1], rgb[p + 2]);
      lab[i * 3] = clamp(Math.round(value.l * 255 / 100), 0, 255);
      lab[i * 3 + 1] = clamp(Math.round(value.a + 128), 0, 255);
      lab[i * 3 + 2] = clamp(Math.round(value.b + 128), 0, 255);
      gray[i] = Math.round(lumaRgb(rgb[p], rgb[p + 1], rgb[p + 2]));
    }
    return { canvas, image, lab, gray };
  }
  progress('Триматрикс: подготавливаю эталон…');
  const ref = await canonical(task.reference);
  progress('Триматрикс: подготавливаю образец…');
  const cmp = await canonical(task.sample);
  const zones = TrimatrixAlgorithm.compare(ref.lab, cmp.lab, ref.gray, cmp.gray, width, height,
    row => { if (row % 3 === 0) progress(`Триматрикс: зоны ${row}/27…`); });
  let geometry = null, shift = { x: 0, y: 0 };
  if (task.includeGeometry) {
    progress('Триматрикс: строю ЧБ геометрию…');
    const re = buildEdges(ref.image.data, width, height), ce = buildEdges(cmp.image.data, width, height);
    shift = estimateResidualShift(re.luma, ce.luma, ref.image.data, cmp.image.data, width, height);
    geometry = await compareGeometry(re.mask, ce.mask, width, height, shift);
  }
  const map = new ImageData(width, height), cellArea = width / 27 * height / 27;
  let totalDelta = 0, maxDelta = 0, diffZones = 0, strongZones = 0;
  for (let i = 0; i < 729; i++) {
    const d = zones.level3[i]; totalDelta += d; maxDelta = Math.max(maxDelta, d);
    if (d >= 3) diffZones++;
    if (d >= 6) strongZones++;
    let r, g, b = 30, a;
    if (d < 3) { r = 30; g = 200; a = clamp(Math.trunc(d / 3 * 100), 20, 100); }
    else if (d < 6) { const t = (d - 3) / 3; r = Math.trunc(30 + 225 * t); g = Math.trunc(200 - 50 * t); a = Math.trunc(100 + 120 * t); }
    else { r = 220; g = 20; b = 20; a = 220; }
    const x0 = i % 27 * width / 27, y0 = Math.floor(i / 27) * height / 27;
    for (let y = y0; y < y0 + height / 27; y++) for (let x = x0; x < x0 + width / 27; x++) {
      const p = (y * width + x) * 4;
      map.data[p] = r; map.data[p + 1] = g; map.data[p + 2] = b; map.data[p + 3] = a;
    }
  }
  progress('Триматрикс: сохраняю результат…');
  const diffPng = await imageDataToPng(map);
  const geometryPng = geometry ? await imageDataToPng(geometry.map) : null;
  const refCanonical = task.includeCanonical ? await canvasToPng(ref.canvas) : null;
  const cmpCanonical = task.includeCanonical ? await canvasToPng(cmp.canvas) : null;
  const result = { type: 'compareResult', trimatrixEnabled: true, similarity: zones.score,
    labScore: zones.score, level0: zones.level0.buffer, level1: zones.level1.buffer,
    level2: zones.level2.buffer, level3: zones.level3.buffer,
    shiftDL: zones.shiftDL, shiftDA: zones.shiftDA, shiftDB: zones.shiftDB,
    diffPixels: Math.round(diffZones * cellArea), totalPixels: width * height,
    refWidth: width, refHeight: height, sampleWidth: width, sampleHeight: height,
    meanDeltaE: totalDelta / 729, maxDeltaE: maxDelta, defectZoneCount: strongZones,
    defectAreaPercent: diffZones / 729 * 100, diffPng, geometryPng, refCanonical, cmpCanonical,
    geometryScore: geometry ? geometry.score : null, geometryShiftPx: Math.hypot(shift.x, shift.y),
    geometryMissingPercent: geometry ? geometry.missingPercent : null,
    geometryExtraPercent: geometry ? geometry.extraPercent : null,
    geometryOverlapPixels: geometry ? geometry.overlap : null,
    geometryMissingPixels: geometry ? geometry.missing : null,
    geometryExtraPixels: geometry ? geometry.extra : null };
  const transfers = [diffPng, result.level0, result.level1, result.level2, result.level3];
  if (geometryPng) transfers.push(geometryPng);
  if (refCanonical) transfers.push(refCanonical);
  if (cmpCanonical) transfers.push(cmpCanonical);
  self.postMessage(result, transfers);
}
