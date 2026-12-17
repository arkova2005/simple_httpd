#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
echo "PWD: $(pwd)"
echo "DUNE: $(which dune)"
dune runtest 2>&1
echo "EXIT: $?"