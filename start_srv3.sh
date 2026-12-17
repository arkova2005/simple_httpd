#!/usr/bin/env bash
cd /root/simple_httpd
eval $(opam env --switch=5.3.0)
dune exec examples/caching.exe -- -p 8083 > /tmp/server.log 2>&1 &
PID=$!
disown
echo "Server PID: $PID"