Overland GPS Tracker for iOS
============================

https://overland.p3k.app

This app tracks your location in the background and sends the data to a server of your choosing, or saves it to your iCloud Drive. Each point includes:

* GPS location, speed and altitude
* Motion state (walking, running, driving, cycling, stationary) and steps
* Battery level
* The Wi-Fi network, and barometric pressure on phones that have a barometer

Trips record a single outing, such as a walk or a drive, with its own trip mode and settings. Trips show as a Live Activity, can be started from widgets, Control Center, Siri and Shortcuts, and can be saved to Apple Health as workouts.

The app gathers data even when the phone is offline, and sends it in batches at an interval you choose. The settings let you adjust how the app uses Core Location, and filter which points it keeps.

The app sends data to an HTTP endpoint. You can use [an existing server](https://overland.p3k.app/servers) or build your own.

Looking for an Android version? → https://overland.p3k.app/servers#apps

## Documentation

The documentation is on the website:

* [Guide](https://overland.p3k.app/guide) - the Tracker screen, trips and trip modes, the Live Activity, Shortcuts and Siri, widgets, controls and Apple Health
* [Settings](https://overland.p3k.app/settings) - every setting, trip settings, and recommended setups for detail or battery life
* [Servers and apps](https://overland.p3k.app/servers) - servers that work with Overland, and other apps that send data the same way
* [API](https://overland.p3k.app/api) - what the app sends to your server, how to reply, and how your server can configure the app
* [Saving to iCloud Drive](https://overland.p3k.app/icloud)
* [Home Assistant](https://overland.p3k.app/home-assistant)

### Settings

See [Settings](https://overland.p3k.app/settings) on the website.

### Tracking Profiles

The tracking options are saved as named profiles. The Settings tab lists tracking profiles, used while no trip is in progress, and the Trip Settings tab lists trip profiles, used during a trip. One profile in each list is active. To switch, swipe a profile to the right and tap Use. Swipe it to the left to edit, share, copy or delete it.

Settings sent by your server (see Configuration by Server Response below) are kept in a profile named Remote, one in each list. It becomes the active profile whenever the server sends settings that differ from what it sent before. If you switch to another profile, the app stays on it until then.

#### Sharing a profile

Swipe a profile to the left and tap Share to send it by AirDrop or Messages or save it to iCloud Drive. Opening a shared profile adds it to the list, after asking. It is never switched to automatically.

A profile is a JSON file with the extension `.overlandprofile`:

```json
{
  "overland_profile": 1,
  "kind": "trip",
  "name": "Bike Ride",
  "settings": {
    "desired_accuracy": "best",
    "activity_type": "fitness",
    "min_distance": 10
  }
}
```

`kind` is `tracking` or `trip`. The keys and values in `settings` are the ones a server uses in the `main` (tracking) and `trip` parts of its response, and settings that are left out get their default value.

The same profile can be written as a link, with the settings in the query, to put on a web page or in a QR code:

```
overland://profile?kind=trip&name=Bike%20Ride&desired_accuracy=best&activity_type=fitness&min_distance=10
```

The share sheet's Copy Link action copies a profile's link.

## API

See [API](https://overland.p3k.app/api) on the website.

### Trip Records

See [Trip records](https://overland.p3k.app/api#trip-records) on the website.

### Response

See [Response](https://overland.p3k.app/api#response) on the website.

#### Configuration by Server Response

See [Configuration by server response](https://overland.p3k.app/api#configuration-by-server-response) on the website.

## Home Assistant Integration

See [Home Assistant](https://overland.p3k.app/home-assistant) on the website.

## Development Setup

This assumes you have [Xcode](https://developer.apple.com/xcode/) 27 or later and [Homebrew](https://brew.sh) installed. The app uses iOS 27 APIs, so earlier versions of Xcode can't build it.

* `git clone https://github.com/aaronpk/Overland-iOS.git && cd Overland-iOS`
* `brew install cocoapods`
* `pod install`
* `open Overland.xcworkspace` (open the workspace, not the project, or the CocoaPods libraries won't link)
* In Project Navigator, select *Overland*, then under Signing & Capabilities for each of the two targets:
    * *Overland*: Team: your team. Bundle Identifier: *com.yourname.overland*
    * *OverlandLiveActivity*: Team: your team. Bundle Identifier: *com.yourname.overland.LiveActivity*
* Replace the App Group and iCloud container with your own:
    * App Group `group.com.aaronpk.overland`: in Signing & Capabilities for both targets, and in `GPSLogger/Shared/SharedTripState.swift`
    * iCloud container `iCloud.com.aaronpk.overland`: in Signing & Capabilities for the *Overland* target, in `GPSLogger/Info.plist`, and in `GPSLogger/GLCloudFileWriter.m`
* Plug in your iOS device
* Product → Destination → select your device
* Product → Run (⌘R)
* The first time, on your iOS device:
    * Settings → Privacy & Security → Developer Mode: turn it on, and restart when asked
    * Settings → General → VPN & Device Management → your developer app → Trust
* You can now launch the Overland app on your iOS device

The app uses iCloud, Siri, HealthKit, App Groups and Access Wi-Fi Information. A free Personal Team can't sign all of these. If Xcode reports a capability your team can't use, remove it from Signing & Capabilities. Tracking and sending to a server still work, but the matching feature won't:

* iCloud: saving to iCloud Drive
* Siri: the Shortcuts actions and Siri phrases are App Intents, which should keep working without it
* HealthKit: saving trips to Apple Health
* App Groups: the widgets, Control Center controls and Live Activity, which share the app's state through the App Group
* Access Wi-Fi Information: Wi-Fi zones and the Wi-Fi name on points


## License

Contributions from 2017 onward are copyright by Aaron Parecki and contributors

Contributions from 2013-2016 are copyright by Esri, Inc.

Licensed under the Apache License, Version 2.0 (the "License");
you may not use this file except in compliance with the License.
You may obtain a copy of the License at

http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software
distributed under the License is distributed on an "AS IS" BASIS,
WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
See the License for the specific language governing permissions and
limitations under the License.

### Trip mode icons

The trip mode icons, including the extra icons available for custom trip modes, are made from [Material Symbols](https://github.com/google/material-design-icons) (Rounded) by Google, which are also licensed under the Apache License, Version 2.0. A few are changed from the originals:

* E-Bike: the bolt is moved above the bike.
* Self-Driving: Material's car with a sensor dome and arcs added.
* Cargo Bike: not from Material Symbols; drawn for Overland in the same style.
