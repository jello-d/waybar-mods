#pragma once

// tray_focus.hpp - raise a tray item's own window over wayfire IPC, for an app
// that ignores the activation token (patches/tray-focus.patch). Header-only.
//
// WHY: an app declaring no SNI ProvideXdgActivationToken (Signal, Electron)
// cannot raise its window on Activate: it has no input serial of its own, so
// the compositor refuses. The bar knows which process owns the item, and the
// compositor knows that process's windows, so the bar raises it instead.
//
// WHEN, and the order matters:
// - Decided BEFORE Activate, from a snapshot: the item's owner must have
//   EXACTLY ONE mapped toplevel, and it must not be focused already. Zero is
//   a daemon (mux's notifier raises a terminal itself, and a second raiser
//   would race it); several is a guess (which window?); a focused one is the
//   app's own toggle to make (an Electron tray hides a focused window).
// - Carried out when Activate has been answered, so it lands after the app
//   received the click rather than racing ahead of it.
// - The session tray only: a tray on another bus reaches its owner through a
//   proxy, in another pid namespace, and has the token path anyway.
//
// FAILS QUIET by design: no wayfire (another compositor, a lost socket), an
// unknown owner or an IPC error all leave the click exactly as it was, logged
// at debug. A tray click must never cost more than its own effect.

#include <giomm.h>
#include <json/json.h>
#include <spdlog/spdlog.h>

#include <cstdint>
#include <string>

#include "wf_ipc.hpp"

namespace waybar::tray_focus {

// The window to raise after Activate; id < 0 means leave the click alone.
struct Target {
  int64_t id = -1;
  bool minimized = false;
};

// The pid owning `name` on `conn`, from the bus daemon itself (works for a
// unique or a well-known name); 0 when it cannot be had.
inline uint32_t owner_pid(const Glib::RefPtr<Gio::DBus::Connection>& conn,
                          const std::string& name) {
  try {
    auto params = Glib::VariantContainerBase::create_tuple(
        Glib::Variant<Glib::ustring>::create(name));
    auto reply = conn->call_sync("/org/freedesktop/DBus", "org.freedesktop.DBus",
                                 "GetConnectionUnixProcessID", params,
                                 "org.freedesktop.DBus", 200);
    Glib::Variant<guint32> pid;
    reply.get_child(pid, 0);
    return pid.get();
  } catch (const Glib::Error& e) {
    spdlog::debug("tray focus: no owner pid for {}: {}", name, e.what().c_str());
  }
  return 0;
}

// The snapshot rule above, over wayfire's list-views.
inline Target pick(const Json::Value& views, uint32_t pid) {
  Target t;
  int found = 0;
  for (const auto& v : views) {
    if (static_cast<uint32_t>(wf::j_i64(v, "pid", -1)) != pid) continue;
    if (!wf::j_bool(v, "mapped", false)) continue;
    if (wf::j_str(v, "role") != "toplevel" || wf::j_str(v, "type") != "toplevel") {
      continue;
    }
    if (wf::j_str(v, "layer") != "workspace") continue;
    if (++found > 1) return Target{};
    if (wf::j_bool(v, "activated", false)) return Target{};
    t.id = wf::j_i64(v, "id", -1);
    t.minimized = wf::j_bool(v, "minimized", false);
  }
  return t;
}

// Decide at click time, before Activate is sent.
inline Target decide(const Glib::RefPtr<Gio::DBus::Connection>& conn,
                     const std::string& bus_name) {
  const uint32_t pid = owner_pid(conn, bus_name);
  if (pid == 0) return Target{};
  try {
    wf::Client ipc(wf::resolve_socket(Json::Value()));
    return pick(ipc.call("window-rules/list-views", Json::objectValue), pid);
  } catch (const std::exception& e) {
    spdlog::debug("tray focus: list-views failed: {}", e.what());
  }
  return Target{};
}

// Raise it: restore a minimized view first, then focus, which also switches
// the output to the view's workspace.
inline void raise(const Target& t) {
  if (t.id < 0) return;
  try {
    wf::Client ipc(wf::resolve_socket(Json::Value()));
    Json::Value d;
    d["view_id"] = static_cast<Json::Int64>(t.id);
    if (t.minimized) {
      d["state"] = false;
      ipc.call("wm-actions/set-minimized", d);
    }
    Json::Value q;
    q["id"] = static_cast<Json::Int64>(t.id);
    ipc.call("window-rules/focus-view", q);
  } catch (const std::exception& e) {
    spdlog::debug("tray focus: raising view {} failed: {}", t.id, e.what());
  }
}

}  // namespace waybar::tray_focus
