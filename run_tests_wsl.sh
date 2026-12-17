#!/usr/bin/env bash
cd /root/simple_httpd
eval $(opam env --switch=5.3.0)
dune runtest 2>&1