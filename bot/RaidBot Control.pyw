"""
RaidBot Control - small window to start/stop the bot and turn autostart on/off.
Double-click this file to open it. Closing the window does NOT stop the bot.
"""

import os
import socket
import subprocess
import sys
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, ttk

FOLDER = Path(__file__).resolve().parent
BOT = FOLDER / "bot.py"
PIDFILE = FOLDER / "bot.pid"
LOG = FOLDER / "bot.log"
STARTUP = Path(os.environ["APPDATA"]) / r"Microsoft\Windows\Start Menu\Programs\Startup"
AUTOSTART = STARTUP / "RaidBot.bat"
LOCK_PORT = 47831          # same port bot.py uses to make sure only one copy runs
NO_WINDOW = 0x08000000     # CREATE_NO_WINDOW
DETACHED = 0x00000008      # DETACHED_PROCESS


def pythonw() -> str:
    exe = Path(sys.executable)
    w = exe.with_name("pythonw.exe")
    return str(w if w.exists() else exe)


def bot_running() -> bool:
    """bot.py holds a local port while it runs - if we can't take it, it's running."""
    s = socket.socket()
    try:
        s.bind(("127.0.0.1", LOCK_PORT))
        return False
    except OSError:
        return True
    finally:
        s.close()


def start_bot():
    if bot_running():
        return
    subprocess.Popen([pythonw(), str(BOT)], cwd=FOLDER,
                     creationflags=DETACHED | NO_WINDOW, close_fds=True)


def stop_bot() -> bool:
    try:
        pid = int(PIDFILE.read_text().strip())
    except (OSError, ValueError):
        return False
    subprocess.run(["taskkill", "/f", "/pid", str(pid)], creationflags=NO_WINDOW,
                   capture_output=True)
    PIDFILE.unlink(missing_ok=True)
    return True


def set_autostart(on: bool):
    if on:
        AUTOSTART.write_text(f'@start "" "{pythonw()}" "{BOT}"\r\n', encoding="utf-8")
    else:
        AUTOSTART.unlink(missing_ok=True)


# ---------------------------------------------------------------- window ---

root = tk.Tk()
root.title("RaidBot")
root.resizable(False, False)
root.geometry("300x210")

frame = ttk.Frame(root, padding=16)
frame.pack(fill="both", expand=True)

status_row = ttk.Frame(frame)
status_row.pack(fill="x")
dot = tk.Canvas(status_row, width=14, height=14, highlightthickness=0)
dot_id = dot.create_oval(2, 2, 13, 13, fill="grey", outline="")
dot.pack(side="left")
status = ttk.Label(status_row, text="Checking...", font=("Segoe UI", 11, "bold"))
status.pack(side="left", padx=8)

buttons = ttk.Frame(frame)
buttons.pack(fill="x", pady=14)
start_btn = ttk.Button(buttons, text="Start")
stop_btn = ttk.Button(buttons, text="Stop")
start_btn.pack(side="left", expand=True, fill="x", padx=(0, 4))
stop_btn.pack(side="left", expand=True, fill="x", padx=(4, 0))

auto_var = tk.BooleanVar(value=AUTOSTART.exists())
auto_chk = ttk.Checkbutton(frame, text="Start RaidBot with Windows", variable=auto_var)
auto_chk.pack(anchor="w")

log_btn = ttk.Button(frame, text="Open log")
log_btn.pack(fill="x", pady=(14, 0))


def refresh():
    running = bot_running()
    dot.itemconfig(dot_id, fill="#2ecc71" if running else "#e74c3c")
    status.config(text="RaidBot is running" if running else "RaidBot is stopped")
    start_btn.state(["disabled"] if running else ["!disabled"])
    stop_btn.state(["!disabled"] if running else ["disabled"])
    root.after(2000, refresh)


def on_start():
    if not BOT.exists():
        messagebox.showerror("RaidBot", f"bot.py not found in:\n{FOLDER}")
        return
    start_bot()
    status.config(text="Starting...")
    root.after(4000, check_started)


def check_started():
    if not bot_running():
        messagebox.showwarning("RaidBot", "RaidBot did not start.\nClick 'Open log' to see why.")


def on_stop():
    if not stop_bot():
        messagebox.showinfo(
            "RaidBot",
            "RaidBot seems to be running in a cmd window.\n"
            "Close that window (or press Ctrl + C in it) to stop it.")


def on_auto():
    try:
        set_autostart(auto_var.get())
    except OSError as e:
        messagebox.showerror("RaidBot", f"Could not change autostart:\n{e}")
        auto_var.set(AUTOSTART.exists())


def on_log():
    if LOG.exists():
        os.startfile(LOG)
    else:
        messagebox.showinfo("RaidBot", "No log yet. It appears after RaidBot starts from here.")


start_btn.config(command=on_start)
stop_btn.config(command=on_stop)
auto_chk.config(command=on_auto)
log_btn.config(command=on_log)

refresh()
root.mainloop()
