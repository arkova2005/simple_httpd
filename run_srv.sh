#!/usr/bin/env bash
export HOME=/home/arkova
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
exec dune exec examples/caching.exe -- -p 8083