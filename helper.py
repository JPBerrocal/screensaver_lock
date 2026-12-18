#!/usr/bin/env python3
"""Lifecycle helper for jpberrocal.screensaver-lock.

Holds D-Bus idle/sleep inhibitors and an optional empty Hyprland submap while
the password-protected screensaver is active. Watches stdin for EOF/HUP and
POSIX signals so any unexpected shell crash or reload automatically resets the
Hyprland submap, restores cursor visibility, and releases all inhibitors.
"""

import argparse
import json
import os
import signal
import subprocess
import sys

import gi

gi.require_version("Gio", "2.0")
gi.require_version("GLib", "2.0")
from gi.repository import Gio, GLib, GLibUnix

SUBMAP_NAME = "screensaver-lock"
SCREENSAVER_PATTERN = "[/]usr/lib/omarchy-screensaver/omarchy-screensaver"

session_bus = None
screensaver_cookie = None
screensaver_path = None
login_inhibit_fd = None
submap_locked = False
cleaned_up = False
clean_unlock = False
stdin_buffer = b""
main_loop = None


def run_cmd(args, timeout=2.0):
  try:
    result = subprocess.run(
      args,
      stdout=subprocess.PIPE,
      stderr=subprocess.PIPE,
      text=True,
      timeout=timeout,
      check=False,
    )
    return result.returncode, (result.stdout or "").strip(), (result.stderr or "").strip()
  except (OSError, subprocess.SubprocessError):
    return 1, "", ""


def set_cursor_invisible(invisible):
  flag = "true" if invisible else "false"
  rc, _, _ = run_cmd(
    ["hyprctl", "eval", f"hl.config({{ cursor = {{ invisible = {flag} }} }})"]
  )
  if rc != 0:
    run_cmd(["hyprctl", "keyword", "cursor:invisible", flag])


def current_submap():
  rc, out, _ = run_cmd(["hyprctl", "submap"])
  return out if rc == 0 else ""


def enter_submap():
  global submap_locked

  # Omarchy's Hyprland-Lua API: define an inert submap and switch into it.
  lua_enter = (
    f'hl.define_submap("{SUBMAP_NAME}", function() '
    f'hl.bind("VoidSymbol", hl.dsp.no_op()) end); '
    f'hl.dispatch(hl.dsp.submap("{SUBMAP_NAME}"))'
  )
  rc, _, _ = run_cmd(["hyprctl", "eval", lua_enter])
  if rc == 0 and current_submap() == SUBMAP_NAME:
    submap_locked = True
    return True

  # Classic Hyprland fallback (non-Lua config).
  rc, _, _ = run_cmd(["hyprctl", "dispatch", "submap", SUBMAP_NAME])
  if rc == 0 and current_submap() == SUBMAP_NAME:
    submap_locked = True
    return True

  batch = (
    f"keyword submap {SUBMAP_NAME} ; "
    f"keyword bind , VoidSymbol, exec, true ; "
    f"keyword submap reset ; "
    f"dispatch submap {SUBMAP_NAME}"
  )
  rc, _, _ = run_cmd(["hyprctl", "--batch", batch])
  if rc == 0 and current_submap() == SUBMAP_NAME:
    submap_locked = True
    return True

  return False


def reset_submap():
  global submap_locked
  if not submap_locked:
    return
  rc, _, _ = run_cmd(["hyprctl", "eval", 'hl.dispatch(hl.dsp.submap("reset"))'])
  if rc != 0:
    run_cmd(["hyprctl", "dispatch", "submap", "reset"])
  submap_locked = False


def acquire_screensaver_inhibit():
  global session_bus, screensaver_cookie, screensaver_path
  try:
    session_bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
  except GLib.Error:
    return False

  for path in ("/org/freedesktop/ScreenSaver", "/ScreenSaver"):
    try:
      result = session_bus.call_sync(
        "org.freedesktop.ScreenSaver",
        path,
        "org.freedesktop.ScreenSaver",
        "Inhibit",
        GLib.Variant("(ss)", ("screensaver-lock", "Password-protected screensaver active")),
        GLib.VariantType("(u)"),
        Gio.DBusCallFlags.NONE,
        2000,
        None,
      )
      (cookie,) = result.unpack()
      screensaver_cookie = int(cookie)
      screensaver_path = path
      return True
    except GLib.Error:
      continue
  return False


def release_screensaver_inhibit():
  global screensaver_cookie, screensaver_path
  if session_bus is None or screensaver_cookie is None or not screensaver_path:
    return
  try:
    session_bus.call_sync(
      "org.freedesktop.ScreenSaver",
      screensaver_path,
      "org.freedesktop.ScreenSaver",
      "UnInhibit",
      GLib.Variant("(u)", (screensaver_cookie,)),
      None,
      Gio.DBusCallFlags.NONE,
      1000,
      None,
    )
  except GLib.Error:
    pass
  screensaver_cookie = None
  screensaver_path = None


def acquire_login_inhibit():
  global login_inhibit_fd
  try:
    system_bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
  except GLib.Error:
    return False

  for what in ("idle:sleep", "idle"):
    try:
      result, fd_list = system_bus.call_with_unix_fd_list_sync(
        "org.freedesktop.login1",
        "/org/freedesktop/login1",
        "org.freedesktop.login1.Manager",
        "Inhibit",
        GLib.Variant(
          "(ssss)",
          (what, "Screensaver Lock", "Password-protected screensaver active", "block"),
        ),
        GLib.VariantType("(h)"),
        Gio.DBusCallFlags.NONE,
        2000,
        None,
        None,
      )
      if fd_list is None:
        continue
      (fd_index,) = result.unpack()
      login_inhibit_fd = fd_list.steal_fds()[fd_index]
      return True
    except (GLib.Error, IndexError, OSError):
      continue
  return False


def release_login_inhibit():
  global login_inhibit_fd
  if login_inhibit_fd is not None:
    try:
      os.close(login_inhibit_fd)
    except OSError:
      pass
    login_inhibit_fd = None


def kill_orphaned_screensaver():
  run_cmd(["pkill", "-f", SCREENSAVER_PATTERN])


def cleanup(unexpected=False):
  global cleaned_up
  if cleaned_up:
    return
  cleaned_up = True

  if unexpected:
    kill_orphaned_screensaver()
  reset_submap()
  set_cursor_invisible(False)
  release_screensaver_inhibit()
  release_login_inhibit()


def publish_status(screensaver_inhibited, login_inhibited):
  payload = {
    "ready": True,
    "screenSaverInhibited": bool(screensaver_inhibited),
    "loginInhibited": bool(login_inhibited),
    "submapLocked": bool(submap_locked),
  }
  try:
    print(json.dumps(payload), flush=True)
  except BrokenPipeError:
    pass


def handle_command(line):
  global clean_unlock
  cmd = line.strip()
  if cmd == "cursor:show":
    set_cursor_invisible(False)
  elif cmd == "cursor:hide":
    set_cursor_invisible(True)
  elif cmd == "unlock":
    clean_unlock = True
    cleanup(unexpected=False)
    if main_loop is not None:
      main_loop.quit()


def on_stdin(fd, condition, loop):
  global stdin_buffer
  if condition & GLib.IOCondition.IN:
    try:
      chunk = os.read(fd, 4096)
    except OSError:
      chunk = b""
    if not chunk:
      cleanup(unexpected=not clean_unlock)
      loop.quit()
      return GLib.SOURCE_REMOVE
    stdin_buffer += chunk
    while b"\n" in stdin_buffer:
      raw_line, stdin_buffer = stdin_buffer.split(b"\n", 1)
      handle_command(raw_line.decode("utf-8", errors="ignore"))
      if cleaned_up:
        return GLib.SOURCE_REMOVE
    return GLib.SOURCE_CONTINUE

  if condition & (GLib.IOCondition.HUP | GLib.IOCondition.ERR):
    cleanup(unexpected=not clean_unlock)
    loop.quit()
    return GLib.SOURCE_REMOVE

  return GLib.SOURCE_CONTINUE


def on_signal(loop):
  cleanup(unexpected=not clean_unlock)
  loop.quit()
  return GLib.SOURCE_REMOVE


def main():
  global main_loop
  parser = argparse.ArgumentParser(description="Screensaver Lock lifecycle helper")
  parser.add_argument("--submap", action="store_true", help="Lock Hyprland keybindings via submap")
  args = parser.parse_args()

  screensaver_inhibited = acquire_screensaver_inhibit()
  login_inhibited = acquire_login_inhibit()
  if args.submap:
    enter_submap()

  publish_status(screensaver_inhibited, login_inhibited)

  loop = GLib.MainLoop()
  main_loop = loop

  GLibUnix.fd_add_full(
    GLib.PRIORITY_DEFAULT,
    sys.stdin.fileno(),
    GLib.IOCondition.IN | GLib.IOCondition.HUP | GLib.IOCondition.ERR,
    on_stdin,
    loop,
  )
  GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, on_signal, loop)
  GLibUnix.signal_add(GLib.PRIORITY_DEFAULT, signal.SIGINT, on_signal, loop)

  try:
    loop.run()
  finally:
    cleanup(unexpected=not clean_unlock)
  return 0


if __name__ == "__main__":
  sys.exit(main())
