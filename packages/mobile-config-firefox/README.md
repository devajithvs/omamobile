# mobile-config-firefox

[postmarketOS's mobile-config-firefox](https://gitlab.nura.eco/postmarketOS/mobile-config-firefox),
packaged for Omamobile. Firefox's own UI is the desktop one until this config
runs; on a 620 px phone screen the URL bar, tabs, menus and `about:` pages then
fit, touch scrolling and pinch-to-zoom work, and the privacy defaults (no
telemetry, no studies, no search suggestions) apply.

The package installs:

- `/usr/lib/firefox/defaults/pref/mobile-config-prefs.js` — read before
  Firefox's own defaults, turns autoconfig on and sets the touch and layout
  prefs;
- `/usr/lib/firefox/mobile-config-autoconfig.js` — loads the CSS modules into
  the running profile at each start;
- `/usr/lib/mobile-config-firefox/` — those modules and their
  `chrome.manifest`;
- `/usr/lib/firefox/distribution/policies.json` — uBlock Origin, DuckDuckGo,
  no built-in ads (marked `backup=`; a user edit stays).

A Firefox user's choice still wins: the config writes only into
`<profile>/chrome/`, and prefs the user changes later are not overwritten.

**5.x only.** The 4.x autoconfig calls `Cu.import`, which Firefox removed in
128; pinned at 4.3.2 it showed "Failed to read the configuration file" on the
162.0 this phone runs. 5.5.2 uses `ChromeUtils.importESModule` on new Firefox
and is the release the project supports.

## Update

1. Set the tag in `version` (e.g. `5.5.2`).
2. `curl -sL https://gitlab.nura.eco/postmarketOS/mobile-config-firefox/-/archive/<tag>/mobile-config-firefox-<tag>.tar.gz | sha256sum`
   and put the digest in `sha256sums`.
3. `tools/build-packages packages/mobile-config-firefox` (or
   `tools/phone-install-package packages/mobile-config-firefox` while
   developing on a phone).
