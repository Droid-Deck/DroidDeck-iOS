#!/usr/bin/env bash
# lr-up.sh: launch LinuxRunner with JIT unlocked, then open its desktop screen (boots Linux; SSH starts by itself)
cd "$(dirname "$0")" || exit 1
LAUNCH_ENV="LINUXRUNNER_MEMORY_MB=4096" timeout 45 ./venv/Scripts/python.exe jit_enable.py "dev.linuxrunner.app.8XFZ738A9L -LinuxRunnerJITCrashedPaths ()"
