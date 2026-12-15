#!/bin/sh
# Matikan semua service dengan rapi.
set -u
exec /usr/bin/s6-svscanctl -t /etc/s6/services
