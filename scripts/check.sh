#!/usr/bin/env bash
set -euo pipefail
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
cd "$(dirname "$0")/.."
bash scripts/check-network.sh
bash scripts/check-ar.sh
node tests/geolocation-check.mjs
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
xcrun swiftc NotificationService/NotificationService.swift Shared/UserAgent.swift Shared/AlertHistory.swift Shared/AlertMute.swift tests/NotificationServiceCheck.swift -o "$scratch/check-notification"
"$scratch/check-notification"
xcrun swiftc meteocool/lib/MapShare.swift tests/MapShareCheck.swift -o "$scratch/check-share"
"$scratch/check-share"
xcrun swiftc meteocool/StormLog/StormLogRules.swift tests/StormLogCheck.swift -o "$scratch/check-storm-log"
"$scratch/check-storm-log"
xcrun swiftc meteocool/lib/NotificationCoverage.swift tests/NotificationCoverageCheck.swift -o "$scratch/check-notification-coverage"
"$scratch/check-notification-coverage"
xcrun swiftc Shared/AlertHistory.swift tests/AlertHistoryCheck.swift -o "$scratch/check-alerts"
"$scratch/check-alerts"
xcrun swiftc Shared/AlertMute.swift Shared/AlertMute+Rain.swift Shared/RainForecast.swift meteocool/AR/Colormaps.swift tests/AlertMuteCheck.swift -o "$scratch/check-mute"
"$scratch/check-mute"
xcrun swiftc Shared/AlertLanguage.swift tests/AlertLanguageCheck.swift -o "$scratch/check-language"
"$scratch/check-language"
xcrun swiftc Shared/RainForecast.swift meteocool/AR/Colormaps.swift tests/RainForecastCheck.swift -o "$scratch/check-rain"
xcrun swiftc Shared/LiveActivityAlert.swift Shared/AlertHistory.swift Shared/RainForecast.swift meteocool/AR/Colormaps.swift tests/LiveActivityAlertCheck.swift -o "$scratch/check-live-activity-alert"
"$scratch/check-live-activity-alert"
"$scratch/check-rain"
xcrun swiftc meteocool/NativeMap/RadarFrames.swift meteocool/NativeMap/RadarWindow.swift meteocool/NativeMap/RadarPixels.swift meteocool/NativeMap/ColumnValues.swift meteocool/NativeMap/NativeMapLink.swift meteocool/NativeMap/CoreStrings.swift meteocool/NativeMap/VectorTile.swift meteocool/NativeMap/Chrome/TimelinePhysics.swift meteocool/NativeMap/Chrome/ConnectionRules.swift meteocool/AR/Colormaps.swift tests/NativeMapCheck.swift -o "$scratch/check-native-map"
xcrun swiftc meteocool/NativeMap/Point/PointRules.swift meteocool/NativeMap/Point/ReverseGeocoder.swift meteocool/NativeMap/Point/ModelCompareRules.swift meteocool/NativeMap/Point/LightningRules.swift meteocool/NativeMap/Point/FlashToBangRules.swift meteocool/NativeMap/Point/PrecipTypesRules.swift meteocool/NativeMap/CoreStrings.swift tests/NativeMapPointCheck.swift -o "$scratch/check-native-map-point"
"$scratch/check-native-map-point"
"$scratch/check-native-map"
xcrun swiftc meteocool/NativeMap/RadarWindow.swift meteocool/NativeMap/RadarFrames.swift meteocool/NativeMap/RadarPixels.swift meteocool/NativeMap/ColumnValues.swift meteocool/AR/Colormaps.swift meteocool/NativeMap/NativeMapLink.swift meteocool/NativeMap/Chrome/TimelinePhysics.swift tests/ArchiveCheck.swift -o "$scratch/check-archive"
"$scratch/check-archive"
xcrun swiftc meteocool/NativeMap/Chrome/StatusRules.swift meteocool/NativeMap/Chrome/StatusCoverage.swift meteocool/NativeMap/RadarCoverage.swift meteocool/NativeMap/RadarFrames.swift meteocool/NativeMap/RadarWindow.swift meteocool/NativeMap/RadarPixels.swift meteocool/NativeMap/ColumnValues.swift meteocool/AR/Colormaps.swift tests/StatusCheck.swift -o "$scratch/check-status"
"$scratch/check-status" meteocool/NativeMap/radar-coverage.json meteocool/NativeMap/radar-wash.json
xcrun swiftc meteocool/NativeMap/Storms/StormData.swift meteocool/NativeMap/Storms/StormSelection.swift meteocool/NativeMap/Storms/StormDrawing.swift meteocool/NativeMap/Storms/StormRules.swift meteocool/NativeMap/Storms/CloudHintRules.swift meteocool/NativeMap/Storms/CutAngle.swift meteocool/NativeMap/Storms/StormGroupRules.swift meteocool/NativeMap/Storms/StormEasing.swift meteocool/NativeMap/MesocycloneRules.swift meteocool/NativeMap/CoreStrings.swift tests/NativeMapStormsCheck.swift -o "$scratch/check-native-map-storms"
mkdir "$scratch/sweeps"
for quantity in DBZH VRADH; do gunzip -c "tests/fixtures/sweeps/$quantity.mcsw" > "$scratch/sweeps/$quantity.mcsw"; done
xcrun swiftc meteocool/NativeMap/Sites/SiteSweepRules.swift meteocool/NativeMap/Storms/RadarSites.swift tests/NativeMapSitesCheck.swift -o "$scratch/check-native-map-sites"
"$scratch/check-native-map-sites" "$scratch/sweeps"
xcrun swiftc meteocool/NativeMap/Sites/RadarInfoRules.swift meteocool/NativeMap/Storms/RadarSites.swift tests/RadarInfoCheck.swift -o "$scratch/check-radar-info"
"$scratch/check-radar-info" meteocool/NativeMap/RadarInfo
xcrun swiftc meteocool/NativeMap/Stations/StationRules.swift meteocool/NativeMap/Stations/StationAnswers.swift meteocool/NativeMap/Stations/StationGermany.swift meteocool/NativeMap/Stations/StationDefaultRules.swift tests/NativeMapStationsCheck.swift -o "$scratch/check-native-map-stations"
"$scratch/check-native-map-stations"
"$scratch/check-native-map-storms"
xcrun swiftc Shared/RainForecast.swift meteocool/AR/Colormaps.swift RainActivity/Widgets/RainForecast+Widgets.swift RainActivity/Widgets/PreviewCard.swift tests/WidgetCheck.swift -o "$scratch/check-widgets"
"$scratch/check-widgets"
xcrun swiftc meteocool/NativeMap/ThreeD/ThreeDMath.swift meteocool/NativeMap/ThreeD/ThreeDCamera.swift meteocool/NativeMap/ThreeD/ThreeDClouds.swift meteocool/NativeMap/ThreeD/CloudStyle.swift meteocool/NativeMap/ThreeD/ThreeDFraming.swift meteocool/NativeMap/ThreeD/ThreeDStyle.swift meteocool/NativeMap/ThreeD/CellVolume.swift meteocool/AR/StormVolume.swift meteocool/AR/Colormaps.swift tests/NativeMapThreeDCheck.swift -o "$scratch/check-native-map-3d"
"$scratch/check-native-map-3d"

xcrun swiftc meteocool/NativeMap/RadarPixels.swift meteocool/NativeMap/ColumnValues.swift meteocool/AR/Colormaps.swift tests/RadarPixelsCheck.swift -o "$scratch/check-radar-pixels"
"$scratch/check-radar-pixels"
xcrun swiftc meteocool/NativeMap/RadarFrames.swift meteocool/NativeMap/RadarWindow.swift meteocool/NativeMap/RadarPixels.swift meteocool/NativeMap/ColumnValues.swift meteocool/NativeMap/MotionArrowRules.swift meteocool/NativeMap/PlaybackRules.swift meteocool/NativeMap/FrameSwitchRules.swift meteocool/NativeMap/PreviewTileRules.swift meteocool/AR/Colormaps.swift tests/NativeMapRadarCheck.swift -o "$scratch/check-native-map-radar"
"$scratch/check-native-map-radar"
