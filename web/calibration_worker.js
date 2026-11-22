// Calibration is isolated from both Flutter rendering and the comparison worker.
self.onmessage = async ({ data: task }) => {
  let bitmap;
  try {
    const progress = message => self.postMessage({ type: 'progress', message });
    progress('Открываю фото для замера…');
    bitmap = await createImageBitmap(new Blob([task.source]));
    const x = Math.max(0, Math.min(bitmap.width - 1, Math.floor(task.left * bitmap.width)));
    const y = Math.max(0, Math.min(bitmap.height - 1, Math.floor(task.top * bitmap.height)));
    const sw = Math.max(1, Math.min(bitmap.width - x, Math.round(task.width * bitmap.width)));
    const sh = Math.max(1, Math.min(bitmap.height - y, Math.round(task.height * bitmap.height)));
    const scale = Math.min(1, 4096 / Math.max(bitmap.width, bitmap.height));
    const width = Math.max(1, Math.round(sw * scale));
    const height = Math.max(1, Math.round(sh * scale));
    progress('Измеряю выбранную область…');
    const canvas = new OffscreenCanvas(width, height);
    const context = canvas.getContext('2d', { willReadFrequently: true });
    if (!context) throw new Error('Не удалось открыть область фото.');
    context.drawImage(bitmap, x, y, sw, sh, 0, 0, width, height);
    bitmap.close(); bitmap = null;
    const pixels = context.getImageData(0, 0, width, height).data;
    let red = 0, green = 0, blue = 0, count = 0;
    for (let offset = 0; offset < pixels.length; offset += 4) {
      if (pixels[offset + 3] < 250) continue;
      red += pixels[offset]; green += pixels[offset + 1]; blue += pixels[offset + 2]; count++;
    }
    if (!count) throw new Error('В области нет непрозрачных пикселей. Выберите другую область.');
    progress('Сохраняю фрагмент…');
    const thumbnail = new OffscreenCanvas(96, 96);
    const thumbnailContext = thumbnail.getContext('2d');
    thumbnailContext.drawImage(canvas, 0, 0, 96, 96);
    const buffer = await (await thumbnail.convertToBlob({ type: 'image/png' })).arrayBuffer();
    self.postMessage({ type: 'result', red: red / count, green: green / count, blue: blue / count, thumbnail: buffer }, [buffer]);
  } catch (error) {
    self.postMessage({ type: 'error', message: error instanceof Error ? error.message : String(error) });
  } finally { bitmap?.close(); }
};
