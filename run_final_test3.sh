#!/usr/bin/env bash
cd /home/arkova/simple_httpd
eval $(opam env --switch=5.3.0)
dune build >> /home/arkova/test_out.txt 2>> /home/arkova/test_out.txt
echo "BUILD_EXIT: $?" >> /home/arkova/test_out.txt
dune runtest >> /home/arkova/test_out.txt 2>> /home/arkova/test_out.txt
echo "TESTS_EXIT: $?" >> /home/arkova/test_out.txt