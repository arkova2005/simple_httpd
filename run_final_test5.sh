#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
dune build >> /home/arkova/test_out.txt 2>&1
echo "BUILD_EXIT: $?" >> /home/arkova/test_out.txt 2>&1
dune runtest >> /home/arkova/test_out.txt 2>&1
echo "TESTS_EXIT: $?" >> /home/arkova/test_out.txt 2>&1