#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
echo "=== BUILD ==="
dune build
echo "BUILD_EXIT: $?"
echo "=== TESTS ==="
dune runtest
echo "TESTS_EXIT: $?"