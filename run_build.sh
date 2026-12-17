#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
dune build 2>/dev/stdout