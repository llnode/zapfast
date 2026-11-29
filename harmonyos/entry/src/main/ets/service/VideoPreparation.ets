import { BusinessError } from '@kit.BasicServicesKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { media } from '@kit.MediaKit';

export const MAX_VIDEO_BYTES = 64 * 1024 * 1024;

export class PreparedVideo {
  readonly bytes: Uint8Array;
  readonly duration: number;
  readonly width: number;
  readonly height: number;
  readonly thumbnail: number[];

  constructor(bytes: Uint8Array, duration: number, width: number, height: number, thumbnail: number[]) {
    this.bytes = bytes;
    this.duration = duration;
    this.width = width;
    this.height = height;
    this.thumbnail = thumbnail;
  }
}

async function transcode(source: number, length: number, output: string, duration: number): Promise<void> {
  const destination = await fileIo.open(output, fileIo.OpenMode.WRITE_ONLY | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
  try {
    const job = await media.createAVTranscoder();
    try {
      job.fdSrc = { fd: source, offset: 0, length: length };
      job.fdDst = destination.fd;
      const videoBitrate = Math.min(5_000_000, Math.floor(MAX_VIDEO_BYTES * 8 * 0.90 / duration) - 96_000);
      if (videoBitrate < 150_000) {
        throw new Error('Video is too long to compress');
      }
      await job.prepare({
        fileFormat: media.ContainerFormatType.CFT_MPEG_4,
        audioCodec: media.CodecMimeType.AUDIO_AAC, audioBitrate: 96_000,
        videoCodec: media.CodecMimeType.VIDEO_AVC, videoBitrate: videoBitrate
      });
      await new Promise<void>((resolve: () => void, reject: (error: Error) => void) => {
        job.on('complete', () => resolve());
        job.on('error', (error: BusinessError) => reject(new Error('Transcoder error ' + error.code)));
        job.start().catch((error: BusinessError) => reject(new Error('Transcoder start error ' + error.code)));
      });
    } finally {
      await job.release();
    }
  } finally {
    await fileIo.close(destination);
  }
}

async function videoThumbnail(fd: number, size: number, width: number, height: number): Promise<number[]> {
  if (width <= 0 || height <= 0) {
    return [];
  }
  try {
    const generator = await media.createAVImageGenerator();
    try {
      generator.fdSrc = { fd: fd, offset: 0, length: size };
      const scale = Math.min(1, 160 / Math.max(width, height));
      const frame = await generator.fetchFrameByTime(0, media.AVImageQueryOptions.AV_IMAGE_QUERY_CLOSEST_SYNC,
        { width: Math.round(width * scale), height: Math.round(height * scale) });
      try {
        const packer = image.createImagePacker();
        try {
          const jpeg = new Uint8Array(await packer.packing(frame, { format: 'image/jpeg', quality: 72 }));
          return jpeg.byteLength <= 16_384 ? Array.from(jpeg) : [];
        } finally {
          await packer.release();
        }
      } finally {
        await frame.release();
      }
    } finally {
      await generator.release();
    }
  } catch (_) {
    // Some formats can be uploaded even if their first frame cannot be extracted.
    return [];
  }
}

export async function prepareVideo(path: string, converted: string, onConvert: () => void): Promise<PreparedVideo> {
  const source = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
  try {
    const size = (await fileIo.stat(source.fd)).size;
    const header = new Uint8Array(12);
    if (size <= header.length || await fileIo.read(source.fd, header.buffer, { offset: 0 }) !== header.length) {
      throw new Error('Invalid video');
    }
    const ftyp = header[4] === 102 && header[5] === 116 && header[6] === 121 && header[7] === 112;
    const quickTime = header[8] === 113 && header[9] === 116 && header[10] === 32 && header[11] === 32;
    const extractor = await media.createAVMetadataExtractor();
    let metadata: media.AVMetadata;
    try {
      extractor.fdSrc = { fd: source.fd, offset: 0, length: size };
      metadata = await extractor.fetchMetadata();
    } finally {
      await extractor.release();
    }
    const seconds = Number(metadata.duration ?? '0') / 1000;
    if (!Number.isFinite(seconds) || seconds <= 0) {
      throw new Error('Invalid video duration');
    }
    const needsConversion = !ftyp || quickTime || size > MAX_VIDEO_BYTES;
    if (needsConversion) {
      onConvert();
      await transcode(source.fd, size, converted, seconds);
    }
    const file = await fileIo.open(needsConversion ? converted : path, fileIo.OpenMode.READ_ONLY);
    try {
      const bytesCount = (await fileIo.stat(file.fd)).size;
      if (bytesCount > MAX_VIDEO_BYTES) {
        throw new Error('Video exceeds upload limit');
      }
      const bytes = new Uint8Array(bytesCount);
      if (bytesCount <= header.length || await fileIo.read(file.fd, bytes.buffer) !== bytesCount) {
        throw new Error('Incomplete video');
      }
      const width = Number(metadata.videoWidth ?? '0') || 0;
      const height = Number(metadata.videoHeight ?? '0') || 0;
      const thumbnail = await videoThumbnail(file.fd, bytesCount, width, height);
      return new PreparedVideo(bytes, Math.max(1, Math.round(seconds)), width, height, thumbnail);
    } finally {
      await fileIo.close(file);
    }
  } finally {
    await fileIo.close(source);
    await fileIo.unlink(converted).catch(() => {});
  }
}
