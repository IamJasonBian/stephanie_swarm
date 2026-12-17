#!/usr/bin/env python3
"""launchd entry point for one stephanie bot.
Argv: <bot-working-dir>. Loads its .env (CLAUDE_CONFIG_DIR etc) into os.environ,
then exec's the bot binary. Robust against unquoted spaces / commas in .env values.
KeepAlive in the plist handles crash-restart.
"""
import os
import pathlib
import sys


def main() -> None:
    if len(sys.argv) < 2:
        sys.stderr.write(f"usage: {sys.argv[0]} <working-dir>\n")
        sys.exit(2)

    workdir = pathlib.Path(sys.argv[1])
    if not workdir.is_dir():
        sys.stderr.write(f"not a directory: {workdir}\n")
        sys.exit(2)
    os.chdir(workdir)

    env_file = workdir / ".env"
    if env_file.exists():
        for raw in env_file.read_text().splitlines():
            line = raw.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, _, value = line.partition("=")
            key = key.strip()
            value = value.strip()
            # strip a single layer of matched surrounding quotes
            if (
                len(value) >= 2
                and value[0] == value[-1]
                and value[0] in ("'", '"')
            ):
                value = value[1:-1]
            if key:
                os.environ[key] = value

    # Log a STARTED line for the launchd audit. KeepAlive crash-restarts → new line each time.
    try:
        log_path = pathlib.Path.home() / "Library" / "Logs" / "stephanie-launchd.log"
        log_path.parent.mkdir(parents=True, exist_ok=True)
        from datetime import datetime, timezone
        ts = datetime.now(timezone.utc).astimezone().strftime("%Y-%m-%dT%H:%M:%S%z")
        with log_path.open("a") as fh:
            fh.write(f"{ts} STARTED {workdir.name}\n")
        if not os.environ.get("ALLOWED_USERS", "").strip():
            fh.write(f"{ts} WARNING {workdir.name}: ALLOWED_USERS is empty — anyone who finds this bot can use it\n")
    except Exception:
        pass

    binary = "/Users/jasonzb/.local/bin/claude-telegram-bot"
    os.execvp(binary, [binary])


if __name__ == "__main__":
    main()
