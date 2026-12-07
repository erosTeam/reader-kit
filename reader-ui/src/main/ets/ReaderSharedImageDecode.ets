import { image } from '@kit.ImageKit'

export class ReaderSharedImageRequest {
  readonly identity: string
  readonly path: string
  readonly width: number
  readonly height: number
  readonly sourceWidth: number
  readonly sourceHeight: number

  constructor(identity: string, path: string, width: number, height: number, sourceWidth: number, sourceHeight: number) {
    this.identity = identity
    this.path = path
    this.width = width
    this.height = height
    this.sourceWidth = sourceWidth
    this.sourceHeight = sourceHeight
  }

  key(): string { return `${this.identity}:${this.path}:${this.width}x${this.height}` }
}

export async function releaseReaderSharedPixels(pixels: image.PixelMap | undefined): Promise<void> {
  try { await pixels?.release() } catch (_) {}
}

// Limit software decode work to one original at a time. Rows that have left
// the native cache window should never start work waiting in this queue.
let decodeTail: Promise<void> = Promise.resolve()

export function decodeReaderSharedImage(request: ReaderSharedImageRequest, current: () => boolean):
  Promise<image.PixelMap | undefined> {
  const decoded = decodeTail.then(async (): Promise<image.PixelMap | undefined> => {
    if (!current()) return undefined
    let source: image.ImageSource | undefined
    try {
      source = image.createImageSource(request.path)
      const options: image.DecodingOptions = {
        desiredSize: { width: request.width, height: request.height },
        desiredDynamicRange: image.DecodingDynamicRange.SDR,
      }
      // Explicit non-DMA allocation bypasses the HDI JPEG path that delayed
      // RenderService on 197. It leaves the ZIP bytes and export path intact.
      return await source.createPixelMapUsingAllocator(options, image.AllocatorType.SHARE_MEMORY)
    } catch (_) {
      return undefined
    } finally {
      try { await source?.release() } catch (_) {}
    }
  })
  decodeTail = decoded.then((): void => {})
  return decoded
}
