#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
echo "=== BUILD ==="
dune build 2>&1
echo "BUILD_EXIT: $?"
echo "=== TESTS ==="
dune runtest 2>&1
echo "TESTS_EXIT: $?"