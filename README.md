# waybar-mods

A Waybar distribution: pristine upstream
[Waybar](https://github.com/Alexays/Waybar) plus a set of custom Cairo modules
and behaviour patches, built from source into a prefix.

It is **not a fork**. Upstream is fetched at a known-good tag (`refs`), our
additions are dropped onto a clean checkout as overlay sources and applied as
patches, and the result is compiled. Every addition therefore stays a discrete,
upstreamable unit, and the base is refreshed by bumping a single ref rather than
by rebasing a divergent tree. When an addition lands upstream, delete it here
and bump the pin; when the set empties, this repo degenerates to a pass-through
build of pristine Waybar.

## What it adds

Overlay modules (in `overlays/`, registered via `overlays/registration.patch`):

- `wayfire/taskbar`: lists and switches the compositor's windows.
- `sysmon/graph`: a per-metric system monitor drawn as a Cairo line graph
  (this replaced cava, which is disabled in the build).
- `hw/gauge`: brightness / volume / battery, drawn as Cairo glyphs.
- `clock/analog`: a Cairo analog clock face beside the digital clock.
- `media/card`: a now-playing card (cover art, marquee, transport, scrubber).
- `hw/bluetooth`: a Bluetooth indicator reading BlueZ over D-Bus.
- `cal/card`: a next-meeting card with a live countdown.

Behaviour patches (in `patches/`):

- `flush-tooltips`: route every module's tooltip through one shared popup.
- `hover-zoom`: a hover magnifier overlay (opt-in per module).
- `tray-sort`: a stable, config-driven SNI tray order.
- `sni-refetch`: re-fetch SNI properties when the proxy cache races empty, so
  Chromium/Electron tray icons are not dropped.
- `tray-bus`: a tray hosting the items of another D-Bus address (`"bus"`), so
  a second tray can show a separate session's icons (another user's apps,
  through a filtering proxy) apart from the session tray. Optional `"label"`;
  the tray carries the `bus` class for styling.
- `tray-bus-menu`: menus for that tray, from a small dbusmenu client on the
  tray's own connection (`overlays/bus_menu.hpp`), since libdbusmenu only
  reaches the session bus.
- `tray-activate`: click to raise, for every tray. The bar mints an
  xdg-activation token from the click (`overlays/activation_token.hpp`) and
  hands it to the item (SNI `ProvideXdgActivationToken`) before `Activate`,
  since the app gets no input serial of its own from a click on the bar.
- `tray-focus`: what a left click on a session-tray item does, per app.
  `"click"` sets the default and `"click-by-app"` overrides it by window
  app-id, either way. `"activate"` (the default) sends `Activate` as
  upstream does. `"raise"`: when the app's one window is out of view (on
  another workspace, or minimized), the bar takes you to it over wayfire IPC
  instead, so an app whose `Activate` is a show/hide toggle (Signal) does
  not hide a window you cannot see. In view, hidden, or several windows: the
  click goes to the app. (`overlays/tray_focus.hpp`)

  ```jsonc
  "tray": { "click": "activate", "click-by-app": { "signal": "raise" } }
  ```

## Use

```sh
./setup.sh install     # build + install into ~/.local (incremental, no sudo)
./setup.sh verify      # build into a throwaway prefix; prove it still compiles
./setup.sh check       # installed + self-contained + in sync? [OK]/[FAIL]
./setup.sh uninstall   # remove the installed binary + stamp
./setup.sh version     # package version + upstream pin
./setup.sh deps        # the build + test deps (share/deps), one per line
./setup.sh deps install # install the missing ones (sudo apt-get)
```

`install` is incremental: a no-op unless an overlay, a patch, or the upstream
pin changed, so it is safe to run on every provision. The build is entirely
unprivileged (a user build into a user prefix); the installed binary carries a
relative `$ORIGIN/../lib` rpath, so the prefix is self-contained. The
toolchain and every library the build uses are `share/deps`, the only list:
`check` probes it (first, so a box with no waybar yet is told what to
install) and a provisioner installs from it (grammar: shared-notes
`_install-placement.md`, "setup.sh deps").

`overlays/` and `patches/` are Waybar/GTK C++ (gtkmm, cairomm, jsoncpp,
spdlog); follow upstream Waybar's style there, not any consumer's shell
conventions.

## Two-level pin

`refs` pins upstream Waybar to a real tag that this overlay set is tested
against. A consumer tracks *waybar-mods* at its tip; waybar-mods tracks upstream
at `refs`. Bump `WAYBAR_REF` only after `setup.sh verify` (or CI) proves the
overlays and patches still apply and build against the new upstream.

## License

Apache-2.0. Upstream Waybar is MIT; its source is fetched at build time, not
vendored here.
