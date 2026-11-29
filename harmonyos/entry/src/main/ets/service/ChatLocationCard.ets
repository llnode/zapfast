import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { map, mapCommon, petalMaps, staticMap } from '@kit.MapKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export interface SharedLocation {
  latitude: number;
  longitude: number;
  name: string;
  address: string;
  thumbnail: string;
}

let mapPreviewUnauthorized = false;

@Component
export struct ChatLocationCard {
  location: SharedLocation = { latitude: 0, longitude: 0, name: '', address: '', thumbnail: '' };
  locationLabel: string = '';
  openLabel: string = '';
  failureLabel: string = '';
  @State private preview: image.PixelMap | null = null;
  private requested: boolean = false;
  private active: boolean = true;

  aboutToDisappear(): void {
    this.active = false;
    const preview = this.preview;
    this.preview = null;
    if (preview !== null) {
      void preview.release();
    }
  }

  private async loadPreview(): Promise<void> {
    if (this.requested || this.location.thumbnail || mapPreviewUnauthorized) {
      return;
    }
    this.requested = true;
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const point: mapCommon.LatLng = { latitude: this.location.latitude, longitude: this.location.longitude };
      let center = point;
      try {
        const corrected = await map.rectifyCoordinate(context, [{
          location: point, coordinateType: mapCommon.CoordinateType.WGS84
        }]);
        center = corrected[0]?.location ?? point;
      } catch (_) {
        // Coordinate correction may be unavailable when Map Kit cannot determine the routing region.
        center = map.convertCoordinateSync(mapCommon.CoordinateType.WGS84, mapCommon.CoordinateType.GCJ02, point);
      }
      if (!this.active) {
        return;
      }
      const preview = await staticMap.getMapImage(context, {
        location: center, zoom: 16, imageWidth: 450, imageHeight: 252, scale: 2,
        markers: [{ location: center }]
      });
      if (this.active) {
        this.preview = preview;
      } else {
        await preview.release();
      }
    } catch (error) {
      const code = (error as BusinessError).code;
      if (code === 1002600003 || code === 1002600004) {
        mapPreviewUnauthorized = true;
      }
      hilog.info(0xD002, 'WhatsAqqMap', 'Map preview unavailable (%{public}d)', code);
    }
  }

  private async openMap(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      await petalMaps.openMapPoiDetail(context, {
        destinationPosition: { latitude: this.location.latitude, longitude: this.location.longitude },
        destinationName: this.location.name || this.locationLabel,
        destinationAddress: this.location.address || undefined,
        coordinateType: mapCommon.CoordinateType.WGS84
      });
    } catch (_) {
      this.getUIContext().getPromptAction().showToast({ message: this.failureLabel });
    }
  }

  build() {
    Column() {
      Stack() {
        if (this.location.thumbnail) {
          Image('data:image/jpeg;base64,' + this.location.thumbnail).width('100%').height('100%').objectFit(ImageFit.Cover);
        } else if (this.preview !== null) {
          Image(this.preview).width('100%').height('100%').objectFit(ImageFit.Contain);
        } else {
          Column({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.mappin_and_rectangle')).fontSize(28).fontColor(['#D94B4B']);
            Text(this.location.latitude.toFixed(5) + ', ' + this.location.longitude.toFixed(5))
              .fontSize(12).fontColor($r('app.color.zap_bubble_meta'));
          }.alignItems(HorizontalAlign.Center);
        }
      }.width('100%').aspectRatio(16 / 9).borderRadius(9).clip(true)
        .backgroundColor($r('app.color.zap_composer'));
      if (this.location.name || this.location.address) {
        Column({ space: 2 }) {
          if (this.location.name) {
            Text(this.location.name).fontSize(14).fontWeight(FontWeight.Medium)
              .fontColor($r('app.color.zap_bubble_text')).maxLines(2);
          }
          if (this.location.address) {
            Text(this.location.address).fontSize(12).fontColor($r('app.color.zap_bubble_meta')).maxLines(2);
          }
        }.width('100%').padding({ top: 5, left: 4, right: 4 }).alignItems(HorizontalAlign.Start);
      }
    }.width(248).constraintSize({ maxWidth: '100%' })
      .accessibilityText(this.openLabel).onClick(() => { void this.openMap(); })
      .onVisibleAreaChange([0.5], (visible: boolean, ratio: number) => {
        if (visible && ratio >= 0.5) {
          void this.loadPreview();
        }
      });
  }
}
