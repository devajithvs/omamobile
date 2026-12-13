# mobile-config-firefox

postmarketOS's [mobile-config-firefox](https://gitlab.com/postmarketOS/mobile-config-firefox),
packaged unchanged for Omamobile. Firefox's own UI is the desktop one until
this config runs; on a 620 px phone screen the URL bar, tabs, menus and
`about:` pages then fit, touch scrolling and pinch-to-zoom work, and the
privacy defaults (no telemetry, no studies, no search suggestions) apply.

The package installs:

- `/usr/lib/firefox/defaults/pref/mobile-config-prefs.js` — read before
  Firefox's own defaults, turns autoconfig on;
- `/usr/lib/firefox/mobile-config-autoconfig.js` — copies the CSS for the
  running Firefox version into the profile's `chrome/` at each start;
- `/etc/mobile-config-firefox/` — those CSS fragments;
- `/etc/firefox/policies/policies.json` — uBlock Origin, DuckDuckGo, no
  built-in ads (marked `backup=`; a user edit stays).

A Firefox user's choice still wins: the config writes only into
`<profile>/chrome/`, and prefs the user changes later are not overwritten.

## Update

1. Set the tag in `version` (e.g. `4.3.2`).
2. `curl -sL https://gitlab.com/postmarketOS/mobile-config-firefox/-/archive/<tag>/mobile-config-firefox-<tag>.tar.gz | sha256sum`
   and put the digest in `sha256sums`.
3. `tools/build-packages packages/mobile-config-firefox` (or
   `tools/phone-install-package packages/mobile-config-firefox` while
   developing on a phone).
