import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';

const SAMPLE_EDGE = 16;

export class ImageGlassSample {
  readonly sourceWidth: number;
  readonly sourceHeight: number;
  private readonly data: Uint8Array;
  private readonly stride: number;
  private readonly width: number;
  private readonly height: number;

  constructor(data: Uint8Array, stride: number, width: number, height: number,
    sourceWidth: number, sourceHeight: number) {
    this.data = data;
    this.stride = stride;
    this.width = width;
    this.height = height;
    this.sourceWidth = sourceWidth;
    this.sourceHeight = sourceHeight;
  }

  tintAt(x: number, y: number): string {
    const centerX = Math.round(Math.max(0, Math.min(1, x)) * (this.width - 1));
    const centerY = Math.round(Math.max(0, Math.min(1, y)) * (this.height - 1));
    const channels: number[] = [0, 0, 0];
    let weight = 0;
    for (let ry = Math.max(0, centerY - 1); ry <= Math.min(this.height - 1, centerY + 1); ry++) {
      for (let rx = Math.max(0, centerX - 1); rx <= Math.min(this.width - 1, centerX + 1); rx++) {
        const offset = ry * this.stride + rx * 4;
        const alpha = this.data[offset + 3] / 255;
        weight += alpha;
        for (let channel = 0; channel < channels.length; channel++) {
          channels[channel] += this.data[offset + channel] * alpha;
        }
      }
    }
    if (weight <= 0) {
      return '#80A0A9AF';
    }
    return '#90' + channels.map((channel: number): string =>
      Math.round(channel / weight * 0.74 + 32).toString(16).padStart(2, '0')).join('');
  }
}

export async function sampleImageGlass(path: string): Promise<ImageGlassSample> {
  const file = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    try {
      const original = await source.getImageInfo();
      const map = await source.createPixelMap({
        desiredSize: { width: SAMPLE_EDGE, height: SAMPLE_EDGE },
        desiredPixelFormat: image.PixelMapFormat.RGBA_8888
      });
      try {
        const info = await map.getImageInfo();
        const stride = map.getBytesNumberPerRow();
        const buffer = new ArrayBuffer(stride * info.size.height);
        await map.readPixelsToBuffer(buffer);
        return new ImageGlassSample(new Uint8Array(buffer), stride, info.size.width, info.size.height,
          original.size.width, original.size.height);
      } finally {
        await map.release();
      }
    } finally {
      await source.release();
    }
  } finally {
    await fileIo.close(file);
  }
}
