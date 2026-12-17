#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
# Double-fork to detach from parent shell
(
  dune exec examples/caching.exe -- -p 8083 &
)