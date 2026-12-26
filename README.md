# meteocool iOS App

This repository contains the full
[meteocool](https://github.com/meteocool/ios) iOS code, including
background location services, notification code and infrastructure.
Supports iOS 18, 26, and 27; build with Xcode 27.

All components and interaction except the main map view are implemented
natively in Swift (Swift 6 language mode). The map view and all of its data visualization
features and interactions are maintained in the
[meteocool/core](https://github.com/meteocool/core) repository
(ES6/Svelte).

A native port of core's flat radar map, drawn with MapKit, lives in
[`meteocool/NativeMap`](meteocool/NativeMap) and replaces the web map while
Settings → Map View → Native Map (Beta) is on. In simulator debug builds,
`MC_NATIVE_MAP_LINK='?latLonZ=45.8,4.6,7'` opens it at a view, to compare it
with the web map.

The native map's sync state and excluded web features are recorded in
`scripts/core-sync.json`; `AGENTS.md` describes the sync workflow. After
exporting a pinned core tree, also regenerate its NEXRAD sites, station
outline and sweep palettes with `scripts/core-radar-sites.py`,
`scripts/core-station-home.py` and `node scripts/core-sweep-palettes.mjs`,
each given the exported tree.

<a href="https://itunes.apple.com/de/app/meteocool-rain-radar/id1438364623"><img src="https://raw.githubusercontent.com/v4lli/meteocool/master/frontend/assets/download-on-appstore.png" style="width: 49%; float: left;" alt="Download on Apple Appstore"></a>

## Building

The Xcode project is generated from [`project.yml`](project.yml) by
[XcodeGen](https://github.com/yonaskolb/XcodeGen) and is not checked in, so
`meteocool.xcodeproj` never has to be edited (or merged) by hand:

```sh
brew install xcodegen
xcodegen generate
```

Everything builds headless, without opening Xcode:

```sh
./scripts/build.sh     # fast unsigned simulator build
./scripts/run.sh       # build, boot a simulator, install and launch
./scripts/test.sh      # hosted unit tests and UI tests
./scripts/device.sh    # signed build installed on a connected iPhone
./scripts/release.sh   # archive + export a signed App Store .ipa
```

To sign with your own Apple Developer team, copy `Local.xcconfig.example` to
`Local.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM` and `BUNDLE_PREFIX`.

## meteocool ❤️ Open-Source

We welcome all contributions! If you're looking to implement a
feature that is not yet on our
[Issues](https://github.com/meteocool/ios/issues) page, please
create one and let's discuss. 😊

## Credit Where Credit is Due

The meteocool iOS application is maintained by Nina Loser, Florian
Mauracher and Valentin Dornauer.

All code is offered under the AGPL-3.0 license to encourage
collaboration and open-source innovation in meteorology and earth
sciences. Contributions are welcome under the project's
[Contributor Licence Agreement](CLA.md); see
[CONTRIBUTING.md](CONTRIBUTING.md).

Third-party material in this repository (the artwork from Freepik and
other sources, and the bundled open-source packages) is not covered by
the AGPL and stays under its authors' own terms. The app lists it under
Settings → Data Sources & Licences.

## Integration verification

Run `bash scripts/check.sh` for the standalone checks. Native UI has no Swift package dependencies.

With an iOS simulator booted, run `bash scripts/check-location.sh <UDID>` for
location delivery and CarPlay ownership, and `bash scripts/check-web-cache.sh <UDID>`
for background cache-cleanup lifetimes. These checks use controlled OS/transport
boundaries and do not send registrations to a live backend.
