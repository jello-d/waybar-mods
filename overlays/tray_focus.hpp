#pragma once

// tray_focus.hpp - what a left click on a session-tray item does, per app
// (patches/tray-focus.patch). Header-only.
//
//   "click": "activate",                 default for every item
//   "click-by-app": { "signal": "raise" }  per window app-id, either way
//
// activate: send Activate, as upstream does (tray-activate.patch adds the
//   token). The app decides what a click means.
// raise: when the item's owner has EXACTLY ONE mapped toplevel and it is OUT
//   OF VIEW (on another workspace of its output, or minimized), take the user
//   to it over wayfire IPC INSTEAD of Activate: restore it, then focus-view,
//   which switches that output's workspace. In view, hidden (no window), or
//   several windows: Activate as usual, so the app's own toggle still works.
//
// WHY: Signal (Electron) treats Activate as a show/hide toggle that counts a
// mapped window as visible. With its window on another workspace the first
// click HIDES it (unmapped, out of sight), and the next one maps a brand-new
// view on the current workspace. A raise after Activate is always too late,
// so the decision is taken BEFORE Activate, and an intercepted click never
// reaches the app.
//
// The app-id names the WINDOW, which is what a raise needs; an SNI Id often
// names nothing (Electron's is a generic chrome_status_icon_N). Every item
// with no window, mux's notifier among them, therefore always Activates: its
// daemon raises its own terminal, and a second raiser would race it.
//
// "In view" means visible on ANY output (the user's call): list-views
// geometry is relative to the output's current workspace, so a view is in
// view when its centre lies inside its output and it is not minimized. That
// is wayfire's own rule for which workspace a view is on.
//
// Session tray only: a tray on another bus reaches its owner through a proxy,
// in another pid namespace. Every failure (no wayfire, no pid, IPC error)
// falls back to Activate, at debug: a click must never do less than upstream.

#include <giomm.h>
#include <json/json.h>
#include <spdlog/spdlog.h>

#include <cstdint>
#include <map>
#include <set>
#include <string>

#include "wf_ipc.hpp"

namespace waybar::tray_focus {

enum class Mode { Activate, Raise };

// The parsed "click" / "click-by-app" keys.
struct Policy {
  Mode fallback = Mode::Activate;
  std::map<std::string, Mode> by_app;

  Mode for_app(const std::string& app_id) const {
    auto it = by_app.find(app_id);
    return it == by_app.end() ? fallback : it->second;
  }
};

inline bool parse_mode(const Json::Value& v, Mode& out) {
  if (!v.isString()) return false;
  if (v.asString() == "activate") out = Mode::Activate;
  else if (v.asString() == "raise") out = Mode::Raise;
  else return false;
  return true;
}

// Every item parses the same tray config, so say each problem once.
inline void complain(const std::string& msg) {
  static std::set<std::string> said;
  if (said.insert(msg).second) spdlog::error("tray: {}", msg);
}

// Read the keys LOUDLY: a mistyped mode is an error naming the key, and that
// entry keeps the default, never a guess.
inline Policy parse_policy(const Json::Value& config) {
  Policy p;
  if (config.isMember("click") && !parse_mode(config["click"], p.fallback)) {
    complain("\"click\" must be \"activate\" or \"raise\"; using activate");
  }
  const auto& apps = config["click-by-app"];
  if (apps.isNull()) return p;
  if (!apps.isObject()) {
    complain("\"click-by-app\" must be an object of app-id: mode");
    return p;
  }
  for (const auto& app : apps.getMemberNames()) {
    Mode m;
    if (parse_mode(apps[app], m)) {
      p.by_app[app] = m;
    } else {
      complain("click-by-app \"" + app + "\" must be \"activate\" or \"raise\"");
    }
  }
  return p;
}

// The window to take the user to; id < 0 means send Activate as usual.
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

// Output id -> its size, from list-outputs.
inline std::map<int64_t, std::pair<int64_t, int64_t>> output_sizes(
    const Json::Value& outputs) {
  std::map<int64_t, std::pair<int64_t, int64_t>> sizes;
  for (const auto& o : outputs) {
    const auto& g = o["geometry"];
    sizes[wf::j_i64(o, "id", -1)] = {wf::j_i64(g, "width", 0), wf::j_i64(g, "height", 0)};
  }
  return sizes;
}

// In view: not minimized, and its centre inside its output (geometry is
// relative to that output's current workspace). Unknown output: in view,
// which falls back to Activate.
inline bool in_view(const Json::Value& v,
                    const std::map<int64_t, std::pair<int64_t, int64_t>>& sizes) {
  if (wf::j_bool(v, "minimized", false)) return false;
  auto it = sizes.find(wf::j_i64(v, "output-id", -1));
  if (it == sizes.end()) return true;
  const auto& g = v["geometry"];
  const int64_t cx = wf::j_i64(g, "x", 0) + wf::j_i64(g, "width", 0) / 2;
  const int64_t cy = wf::j_i64(g, "y", 0) + wf::j_i64(g, "height", 0) / 2;
  return cx >= 0 && cx < it->second.first && cy >= 0 && cy < it->second.second;
}

// The rule above, over list-views and list-outputs.
inline Target pick(const Json::Value& views, const Json::Value& outputs, uint32_t pid,
                   const Policy& policy) {
  const Json::Value* only = nullptr;
  for (const auto& v : views) {
    if (static_cast<uint32_t>(wf::j_i64(v, "pid", -1)) != pid) continue;
    if (!wf::j_bool(v, "mapped", false)) continue;
    if (wf::j_str(v, "role") != "toplevel" || wf::j_str(v, "type") != "toplevel") {
      continue;
    }
    if (wf::j_str(v, "layer") != "workspace") continue;
    if (only != nullptr) return Target{};  // several: no guessing
    only = &v;
  }
  if (only == nullptr) return Target{};
  if (policy.for_app(wf::j_str(*only, "app-id")) != Mode::Raise) return Target{};
  if (in_view(*only, output_sizes(outputs))) return Target{};
  return Target{wf::j_i64(*only, "id", -1), wf::j_bool(*only, "minimized", false)};
}

// Decide at click time, before anything is sent to the item.
inline Target decide(const Glib::RefPtr<Gio::DBus::Connection>& conn,
                     const std::string& bus_name, const Policy& policy) {
  if (policy.fallback == Mode::Activate && policy.by_app.empty()) return Target{};
  const uint32_t pid = owner_pid(conn, bus_name);
  if (pid == 0) return Target{};
  try {
    wf::Client ipc(wf::resolve_socket(Json::Value()));
    auto views = ipc.call("window-rules/list-views", Json::objectValue);
    auto outputs = ipc.call("window-rules/list-outputs", Json::objectValue);
    return pick(views, outputs, pid, policy);
  } catch (const std::exception& e) {
    spdlog::debug("tray focus: list-views failed: {}", e.what());
  }
  return Target{};
}

// Take the user to it: restore a minimized view first, then focus, which also
// switches the output to the view's workspace. False when that failed, so the
// caller can still send Activate.
inline bool raise(const Target& t) {
  if (t.id < 0) return false;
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
    return true;
  } catch (const std::exception& e) {
    spdlog::debug("tray focus: raising view {} failed: {}", t.id, e.what());
  }
  return false;
}

}  // namespace waybar::tray_focus
