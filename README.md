# Screensaver Lock (`jpberrocal.screensaver-lock`)

An [Omarchy](https://omarchy.org) shell plugin (bar widget + background service) that launches the current system screensaver (`omarchy-launch-screensaver`) and requires your system user password to exit it — **without** sending the computer to system lock (`omarchy-system-lock`) or idle/sleep.

## Features

- **Bar widget launcher**: Click the monitor-lock icon (`󰷛`) in the Omarchy bar to start the current system screensaver immediately (even if automatic idle screensaver is toggled off).
- **Live screensaver underneath**: Runs Omarchy's native Wayland screensaver (`omarchy-launch-screensaver force`) with a transparent fullscreen overlay on top so the screensaver keeps animating smoothly.
- **Hidden-by-default password prompt**: Press any key or click anywhere to reveal the Omarchy-themed password field (typing a character immediately enters it into the field). Press `Esc` or wait 10 seconds without typing to hide the prompt again while keeping the screensaver running.
- **System PAM authentication**: Verifies your user password via Quickshell's native `PamContext` (`omarchy-lock-password`, falling back to `system-auth` / `login`).
- **No idle or system lock**: While active, inhibits both `org.freedesktop.ScreenSaver` (honored natively by Omarchy's idle service without modifying your Stay Awake toggle) and `org.freedesktop.login1` (`idle:sleep`), preventing automatic screen lock, display blanking, or suspend.
- **Temporary Hyprland shortcut lockdown**: Enters an empty Hyprland submap (`screensaver-lock`) while active so compositor keybindings (`Super+Q`, workspace switching, etc.) are blocked until unlocked, and automatically restores bindings on unlock or unexpected shell exit.
- **Bilingual (EN / ES)**: Follows Omarchy's live language setting (`i18n/en.json`, `i18n/es.json`).

## Installation

### From GitHub (recommended)

```bash
omarchy plugin add https://github.com/JPBerrocal/screensaver_lock.git --enable
```

### Local development

```bash
ln -s /path/to/screensaver_lock ~/.config/omarchy/plugins/jpberrocal.screensaver-lock
omarchy-shell shell rescanPlugins
omarchy plugin enable jpberrocal.screensaver-lock --section right
```

## Optional Keyboard Shortcut (IPC)

The service exposes a `ShellIpc` target (`jpberrocal.screensaver-lock`) so you can also trigger it from a Hyprland keybinding or terminal:

```bash
omarchy-shell jpberrocal.screensaver-lock activate
omarchy-shell jpberrocal.screensaver-lock status
```

## Validation & Tests

```bash
omarchy plugin validate .
omarchy agent look plugin .
omarchy agent look plugin . --set previewActive=true
python3 tests/test_plugin.py
```

## Recovery Note

If `omarchy-shell` is forcibly killed while active, the helper process detects the closed stdin pipe and automatically resets the Hyprland submap, restores cursor visibility, and releases all inhibitors. If you ever need to reset manually from a TTY:

```bash
hyprctl eval 'hl.dispatch(hl.dsp.submap("reset"))'
```
