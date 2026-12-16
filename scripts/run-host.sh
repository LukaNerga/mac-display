#!/bin/bash
# Opens the installed app, installing it first if needed.
[ -d "/Applications/Mac Display.app" ] || "$(dirname "$0")/install-host.sh"
open "/Applications/Mac Display.app"
