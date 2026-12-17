#!/usr/bin/env bash
echo "START" > /tmp/test_result.txt
cd /home/arkova/simple_httpd >> /tmp/test_result.txt 2>&1
echo "PWD: $(pwd)" >> /tmp/test_result.txt 2>&1
which dune >> /tmp/test_result.txt 2>&1
eval $(opam env --switch=5.3.0) >> /tmp/test_result.txt 2>&1
which dune >> /tmp/test_result.txt 2>&1
dune runtest >> /tmp/test_result.txt 2>&1
echo "END" >> /tmp/test_result.txt 2>&1