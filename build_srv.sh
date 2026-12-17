#!/usr/bin/env bash
cd /root/simple_httpd
eval $(opam env --switch=5.3.0)
dune build examples/caching.exe 2>&1