#!/usr/bin/env bash
cd /root/simple_httpd
eval $(opam env --switch=5.3.0)
dune clean 2>&1
echo "=== CLEAN DONE ==="
dune runtest > /tmp/test_output.txt 2>&1
echo "EXIT: $?"
echo "=== Diff failures ==="
grep "^File " /tmp/test_output.txt
echo "=== Tail ==="
tail -5 /tmp/test_output.txt
echo "=== Cache test lines ==="
grep -i "cache\|Cache" /tmp/test_output.txt | head -10
echo "=== Qtest ==="
grep -i "SUCCESS\|FAIL\|Error" /tmp/test_output.txt | head -5